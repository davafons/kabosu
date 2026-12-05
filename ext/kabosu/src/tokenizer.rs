use magnus::{gc, DataTypeFunctions, Error, RArray, Ruby, TypedData};
use std::cell::Cell;
use std::ffi::c_void;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use sudachi::analysis::stateful_tokenizer::StatefulTokenizer;
use sudachi::analysis::Mode;
use sudachi::dic::dictionary::JapaneseDictionary;
use sudachi::dic::subset::InfoSubset;
use sudachi::prelude::MorphemeList;

use crate::dictionary::PosTable;
use crate::errors::sudachi_error;
use crate::morpheme::{build_morpheme_data, MorphemeData};
use crate::nogvl::{report_native_memory, run_without_gvl};
use crate::parsing::subset_to_array;
use crate::token_batch::RbTokenBatch;

type Analyzer = StatefulTokenizer<Arc<JapaneseDictionary>>;

/// Idle analyzers owned by one `Kabosu::Tokenizer`. A call checks one out,
/// analyzes with the GVL released and checks it back in, so threads sharing a
/// tokenizer run in parallel and the pool never holds more analyzers than the
/// peak number of concurrent calls. Everything is freed with the tokenizer.
///
/// The lock is only ever taken while holding the GVL. That keeps it
/// uncontended and means no thread can be inside it across a `fork`.
struct AnalyzerPool {
    dict: Arc<JapaneseDictionary>,
    mode: Mode,
    idle: Mutex<Vec<Analyzer>>,
}

impl AnalyzerPool {
    fn new(dict: Arc<JapaneseDictionary>, mode: Mode) -> Self {
        Self {
            dict,
            mode,
            idle: Mutex::new(Vec::new()),
        }
    }

    fn idle(&self) -> MutexGuard<'_, Vec<Analyzer>> {
        self.idle.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn check_out(&self) -> Analyzer {
        let pooled = self.idle().pop();
        pooled.unwrap_or_else(|| {
            report_native_memory(ANALYZER_BYTES);
            StatefulTokenizer::new(self.dict.clone(), self.mode)
        })
    }

    fn check_in(&self, analyzer: Analyzer) {
        self.idle().push(analyzer);
    }

    /// Drops an analyzer that must not be reused.
    fn discard(&self, analyzer: Analyzer) {
        drop(analyzer);
        report_native_memory(-ANALYZER_BYTES);
    }
}

impl Drop for AnalyzerPool {
    fn drop(&mut self) {
        report_native_memory(-ANALYZER_BYTES * self.idle().len() as isize);
    }
}

/// What one analyzer is reported to the GC as. Its lattice and buffers grow
/// with the longest input it has seen and are private to sudachi.rs, so this
/// is the measured footprint after a few ordinary sentences, not an exact size.
const ANALYZER_BYTES: isize = 64 * 1024;

struct AnalyzeOutput {
    morphemes: Vec<MorphemeData>,
    internal_cost: i32,
}

struct AnalyzeJob<'a> {
    analyzer: &'a mut Analyzer,
    dict: &'a Arc<JapaneseDictionary>,
    subset: InfoSubset,
    debug: bool,
    text: String,
    out: Option<Result<AnalyzeOutput, String>>,
}

impl AnalyzeJob<'_> {
    fn run(&mut self) -> Result<AnalyzeOutput, String> {
        analyze_text(
            self.analyzer,
            self.dict,
            self.subset,
            self.debug,
            &self.text,
        )
    }
}

unsafe extern "C" fn analyze_without_gvl(ptr: *mut c_void) -> *mut c_void {
    let job = unsafe { &mut *(ptr as *mut AnalyzeJob<'_>) };
    let outcome = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| job.run()));
    job.out = Some(match outcome {
        Ok(result) => result,
        Err(panic_payload) => {
            let msg = if let Some(s) = panic_payload.downcast_ref::<&str>() {
                format!("panic during tokenization: {s}")
            } else if let Some(s) = panic_payload.downcast_ref::<String>() {
                format!("panic during tokenization: {s}")
            } else {
                "panic during tokenization".to_string()
            };
            Err(msg)
        }
    });
    std::ptr::null_mut()
}

fn analyze_text(
    tokenizer: &mut Analyzer,
    dict: &Arc<JapaneseDictionary>,
    subset: InfoSubset,
    debug: bool,
    text: &str,
) -> Result<AnalyzeOutput, String> {
    tokenizer.set_debug(debug);
    tokenizer.set_subset(subset);
    tokenizer.reset().push_str(text);
    tokenizer.do_tokenize().map_err(|e| e.to_string())?;

    let mut mlist = MorphemeList::empty(dict.clone());
    mlist
        .collect_results(tokenizer)
        .map_err(|e| e.to_string())?;

    let mut morphemes = Vec::with_capacity(mlist.len());
    for i in 0..mlist.len() {
        morphemes.push(build_morpheme_data(&mlist.get(i)));
    }

    Ok(AnalyzeOutput {
        morphemes,
        internal_cost: mlist.get_internal_cost(),
    })
}

fn assert_send_sync<T: Send + Sync>() {}

fn assert_thread_safety() {
    assert_send_sync::<Arc<JapaneseDictionary>>();
    assert_send_sync::<AnalyzerPool>();
}

#[derive(TypedData)]
#[magnus(class = "Kabosu::Tokenizer", mark, free_immediately)]
pub(crate) struct RbTokenizer {
    pool: AnalyzerPool,
    pos_table: PosTable,
    mode: Mode,
    debug: bool,
    subset: InfoSubset,
    last_internal_cost: Cell<i32>,
}

impl DataTypeFunctions for RbTokenizer {
    fn mark(&self, marker: &gc::Marker) {
        self.pos_table.mark(marker);
    }
}

impl RbTokenizer {
    pub(crate) fn new(
        dict: Arc<JapaneseDictionary>,
        pos_table: PosTable,
        mode: Mode,
        subset: InfoSubset,
        debug: bool,
    ) -> Self {
        assert_thread_safety();

        Self {
            pool: AnalyzerPool::new(dict, mode),
            pos_table,
            mode,
            debug,
            subset,
            last_internal_cost: Cell::new(0),
        }
    }

    fn analyze(&self, text: String) -> Result<AnalyzeOutput, Error> {
        let mut analyzer = self.pool.check_out();
        let mut job = AnalyzeJob {
            analyzer: &mut analyzer,
            dict: &self.pool.dict,
            subset: self.subset,
            debug: self.debug,
            text,
            out: None,
        };

        run_without_gvl(&mut job, analyze_without_gvl);

        let out = job
            .out
            .take()
            .unwrap_or_else(|| Err("tokenization job did not produce a result".to_string()));
        // An analyzer that panicked mid-analysis is in an unknown state: drop it
        // rather than hand it to the next call.
        if matches!(&out, Err(msg) if msg.starts_with("panic during tokenization")) {
            self.pool.discard(analyzer);
        } else {
            self.pool.check_in(analyzer);
        }

        match out {
            Ok(output) => {
                self.last_internal_cost.set(output.internal_cost);
                Ok(output)
            }
            Err(msg) => Err(sudachi_error(msg)),
        }
    }

    pub(crate) fn tokenize(&self, text: String) -> Result<RbTokenBatch, Error> {
        let analyzed = self.analyze(text)?;
        Ok(RbTokenBatch::new(
            analyzed.morphemes,
            self.pool.dict.clone(),
            self.pos_table,
            self.debug,
            analyzed.internal_cost,
        ))
    }

    pub(crate) fn mode(&self) -> String {
        self.mode.to_string()
    }

    pub(crate) fn fields(&self) -> Result<RArray, Error> {
        let ruby = Ruby::get().unwrap();
        subset_to_array(&ruby, self.subset)
    }

    pub(crate) fn is_debug(&self) -> bool {
        self.debug
    }

    pub(crate) fn internal_cost(&self) -> i32 {
        self.last_internal_cost.get()
    }
}
