use std::ffi::c_void;

type RbNoGvlFn = unsafe extern "C" fn(*mut c_void) -> *mut c_void;
type RbUnblockFn = unsafe extern "C" fn(*mut c_void);

unsafe extern "C" {
    fn rb_thread_call_without_gvl(
        func: Option<RbNoGvlFn>,
        data1: *mut c_void,
        ubf: Option<RbUnblockFn>,
        data2: *mut c_void,
    ) -> *mut c_void;
    fn rb_gc_adjust_memory_usage(diff: isize);
    fn ruby_xmalloc(size: usize) -> *mut c_void;
    fn ruby_xfree(ptr: *mut c_void);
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

pub(crate) fn run_without_gvl<T>(task: &mut T, func: RbNoGvlFn) {
    // SAFETY:
    // - `task` remains alive during this call.
    // - `func` only works with Rust data and does not call Ruby APIs.
    unsafe {
        rb_thread_call_without_gvl(
            Some(func),
            (task as *mut T).cast::<c_void>(),
            None,
            std::ptr::null_mut(),
        );
    }
}
