use magnus::{gc, DataTypeFunctions, Error, RArray, RString, Ruby, Symbol, TypedData};
use std::mem::size_of;
use std::sync::{Mutex, MutexGuard, PoisonError};
use sudachi::analysis::mlist::MorphemeList;
use sudachi::analysis::stateful_tokenizer::StatefulTokenizer;
use sudachi::analysis::Mode;
use sudachi::dic::subset::InfoSubset;

use crate::dictionary::{Dict, PosTable};
use crate::errors::{panic_message, tokenization_error};
use crate::morpheme_list::RbMorphemeList;
use crate::nogvl::{report_native_memory, without_gvl};
use crate::parsing::{mode_symbol, push_utf8, subset_to_array};

type Analyzer = StatefulTokenizer<Dict>;

/// What one analyzer is reported to the GC as. Its lattice and buffers grow
/// with the longest input it has seen and are private to sudachi.rs, so this
/// is the measured footprint after a few ordinary sentences, not an exact size.
const ANALYZER_BYTES: usize = 64 * 1024;

/// Idle analyzers owned by one `Kabosu::Tokenizer`. A call checks one out,
/// analyzes with the GVL released and checks it back in, so threads sharing a
/// tokenizer run in parallel and the pool never holds more analyzers than the
/// peak number of concurrent calls. Everything is freed with the tokenizer.
///
/// The lock is only ever taken while holding the GVL. That keeps it
/// uncontended and means no thread can be inside it across a `fork`.
struct AnalyzerPool {
    dict: Dict,
    mode: Mode,
    subset: InfoSubset,
    debug: bool,
    idle: Mutex<Vec<Analyzer>>,
}

impl AnalyzerPool {
    fn idle(&self) -> MutexGuard<'_, Vec<Analyzer>> {
        self.idle.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn check_out(&self) -> Analyzer {
        let pooled = self.idle().pop();
        pooled.unwrap_or_else(|| {
            report_native_memory(ANALYZER_BYTES as isize);
            let mut analyzer = StatefulTokenizer::create(self.dict.clone(), self.debug, self.mode);
            analyzer.set_subset(self.subset);
            analyzer
        })
    }

    fn check_in(&self, analyzer: Analyzer) {
        self.idle().push(analyzer);
    }

    /// Drops an analyzer that must not be reused.
    fn discard(&self, analyzer: Analyzer) {
        drop(analyzer);
        report_native_memory(-(ANALYZER_BYTES as isize));
    }

    fn native_bytes(&self) -> usize {
        self.idle().len() * ANALYZER_BYTES
    }
}

impl Drop for AnalyzerPool {
    fn drop(&mut self) {
        report_native_memory(-(self.native_bytes() as isize));
    }
}

#[derive(TypedData)]
#[magnus(class = "Kabosu::Tokenizer", mark, size, free_immediately)]
pub(crate) struct RbTokenizer {
    pool: AnalyzerPool,
    pos_table: PosTable,
}

impl DataTypeFunctions for RbTokenizer {
    fn mark(&self, marker: &gc::Marker) {
        self.pos_table.mark(marker);
    }

    fn size(&self) -> usize {
        size_of::<Self>() + self.pool.native_bytes()
    }
}

impl RbTokenizer {
    pub(crate) fn new(
        dict: Dict,
        pos_table: PosTable,
        mode: Mode,
        subset: InfoSubset,
        debug: bool,
    ) -> Self {
        // What sudachi.rs itself turns the request into: see
        // `StatefulTokenizer::set_subset`.
        let mode_subset = match mode {
            Mode::A => InfoSubset::SPLIT_A,
            Mode::B => InfoSubset::SPLIT_B,
            Mode::C => InfoSubset::empty(),
        };
        Self {
            pool: AnalyzerPool {
                dict,
                mode,
                subset: (subset | mode_subset).normalize(),
                debug,
                idle: Mutex::new(Vec::new()),
            },
            pos_table,
        }
    }

    /// Safe to call from any number of Ruby threads at once: each call works on
    /// its own analyzer, and only the analysis itself runs without the GVL.
    pub(crate) fn tokenize(&self, text: RString) -> Result<RbMorphemeList, Error> {
        let mut analyzer = self.pool.check_out();
        if let Err(error) = push_utf8(text, analyzer.reset()) {
            self.pool.check_in(analyzer);
            return Err(error);
        }

        // The text has been copied into the analyzer, so nothing in here
        // refers to a Ruby object.
        let analyzed = match without_gvl(|| analyzer.do_tokenize()) {
            Ok(analyzed) => analyzed,
            // An analyzer that panicked mid-analysis is in an unknown state:
            // drop it rather than hand it to the next call.
            Err(panic) => {
                self.pool.discard(analyzer);
                return Err(tokenization_error(format_args!(
                    "panic during tokenization: {}",
                    panic_message(&*panic)
                )));
            }
        };

        let mut list = MorphemeList::empty(self.pool.dict.clone());
        let collected = analyzed.and_then(|()| list.collect_results(&mut analyzer));
        self.pool.check_in(analyzer);
        collected.map_err(tokenization_error)?;

        let path_cost = list.get_internal_cost();
        Ok(RbMorphemeList::new(list, self.pos_table, Some(path_cost)))
    }

    pub(crate) fn mode(ruby: &Ruby, rb_self: &Self) -> Symbol {
        mode_symbol(ruby, rb_self.pool.mode)
    }

    /// The word-info fields this tokenizer loads: the ones it was asked for
    /// plus those they and the split mode depend on.
    pub(crate) fn fields(ruby: &Ruby, rb_self: &Self) -> Result<RArray, Error> {
        subset_to_array(ruby, rb_self.pool.subset)
    }

    pub(crate) fn is_debug(&self) -> bool {
        self.pool.debug
    }
}
