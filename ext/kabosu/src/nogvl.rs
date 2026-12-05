use std::any::Any;
use std::ffi::c_void;
use std::panic::{catch_unwind, AssertUnwindSafe};

use magnus::rb_sys::{protect, AsRawValue};
use magnus::{Error, Ruby};

use crate::errors::panic_message;

unsafe extern "C" {
    fn rb_thread_call_without_gvl(
        func: Option<unsafe extern "C" fn(*mut c_void) -> *mut c_void>,
        data1: *mut c_void,
        ubf: Option<unsafe extern "C" fn(*mut c_void)>,
        data2: *mut c_void,
    ) -> *mut c_void;
    fn rb_gc_adjust_memory_usage(diff: isize);
    fn ruby_xmalloc(size: usize) -> *mut c_void;
    fn ruby_xfree(ptr: *mut c_void);
}

struct Call<F, R> {
    func: Option<F>,
    result: Option<std::thread::Result<R>>,
}

unsafe extern "C" fn trampoline<F: FnOnce() -> R, R>(data: *mut c_void) -> *mut c_void {
    // SAFETY: `data` is the `Call` that `without_gvl` keeps alive on its stack
    // for the duration of this call.
    let call = unsafe { &mut *data.cast::<Call<F, R>>() };
    if let Some(func) = call.func.take() {
        // A panic must not unwind into Ruby's C frames.
        call.result = Some(catch_unwind(AssertUnwindSafe(func)));
    }
    std::ptr::null_mut()
}

/// Why `without_gvl` has no result to give.
pub(crate) enum Stopped {
    /// The function panicked.
    Panic(Box<dyn Any + Send>),
    /// Ruby delivered an exception, `Thread#kill` or a signal to this thread
    /// around the call. Returning it from the method re-raises it.
    Raised(Error),
}

impl Stopped {
    /// The error to return to Ruby: the pending exception itself, or the one
    /// `on_panic` makes of the panic message.
    pub(crate) fn into_error(self, on_panic: impl FnOnce(&str) -> Error) -> Error {
        match self {
            Self::Panic(panic) => on_panic(panic_message(&*panic)),
            Self::Raised(error) => error,
        }
    }
}

/// Runs `func` with the GVL released, so other Ruby threads run meanwhile.
///
/// `func` must not touch Ruby: no Ruby objects, no Ruby API. The `Send` bound
/// enforces the first half, since magnus values are not `Send` and so cannot
/// be captured. There is no unblock function: `func` always runs to the end,
/// so keep it short.
///
/// Ruby checks for interrupts when it takes the GVL back, and raises from
/// there: `Thread#raise`, `Timeout`, `Thread#kill`, a signal handler that
/// raises. That jump would skip every Rust destructor between here and the
/// method boundary, so it is caught and handed back as `Stopped::Raised`
/// instead. The caller cleans up and returns it, and only then is it raised.
/// Whatever `func` had produced by then is dropped here.
pub(crate) fn without_gvl<F, R>(func: F) -> Result<R, Stopped>
where
    F: FnOnce() -> R + Send,
{
    let mut call = Call {
        func: Some(func),
        result: None,
    };
    let nil = Ruby::get()
        .expect("the GVL is only released by a thread that holds it")
        .qnil()
        .as_raw();
    let data = (&raw mut call).cast::<c_void>();
    // The closure holds nothing that needs dropping, so the jump `protect`
    // catches skips no destructor.
    let returned = protect(|| {
        // SAFETY: `call` outlives the call, and `trampoline` is instantiated
        // for exactly its type.
        unsafe {
            rb_thread_call_without_gvl(Some(trampoline::<F, R>), data, None, std::ptr::null_mut());
        }
        nil
    });
    match (returned, call.result) {
        (Err(raised), _) => Err(Stopped::Raised(raised)),
        (Ok(_), Some(Ok(result))) => Ok(result),
        (Ok(_), Some(Err(panic))) => Err(Stopped::Panic(panic)),
        (Ok(_), None) => {
            unreachable!("rb_thread_call_without_gvl returned without running the function")
        }
    }
}

/// Tells Ruby's GC about native memory it cannot see, so that churning through
/// objects that are small on the Ruby heap but large off it still triggers
/// collections. Every positive report must be matched by a negative one when
/// the memory is freed. Must be called with the GVL held.
///
/// `rb_gc_adjust_memory_usage` only records the number: the limit is checked
/// when Ruby itself next allocates through `xmalloc`. A caller that does
/// nothing but create tokenizers may never do that, so a growing report is
/// followed by a one-byte allocation to run the check now.
pub(crate) fn report_native_memory(bytes: isize) {
    // SAFETY: these only touch the GC's malloc accounting; the GVL is held.
    unsafe {
        rb_gc_adjust_memory_usage(bytes);
        if bytes > 0 {
            ruby_xfree(ruby_xmalloc(1));
        }
    }
}
