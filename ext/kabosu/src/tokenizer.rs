use magnus::{gc, DataTypeFunctions, Error, RArray, RString, Ruby, Symbol, TryConvert, TypedData};
use std::mem::size_of;
use std::sync::{Mutex, MutexGuard, PoisonError};
use sudachi::analysis::mlist::MorphemeList;
use sudachi::analysis::stateful_tokenizer::StatefulTokenizer;
use sudachi::analysis::Mode;
use sudachi::dic::subset::InfoSubset;
use sudachi::error::SudachiResult;

use crate::dictionary::{Dict, PosTable};
use crate::errors::{panic_message, tokenization_error};
use crate::morpheme_list::{Analysis, RbMorphemeList};
use crate::nogvl::{report_native_memory, without_gvl};
use crate::parsing::{mode_symbol, push_utf8, subset_to_array};

type Analyzer = StatefulTokenizer<Dict>;

/// Analyzes the text already written into `analyzer` and moves the result out
/// of it. Runs without the GVL: the list it makes is not shared with anything
/// until it is handed back to the calling thread.
fn analyze(analyzer: &mut Analyzer, dict: &Dict) -> SudachiResult<Analysis> {
    analyzer.do_tokenize()?;
    let mut list = MorphemeList::empty(dict.clone());
    list.collect_results(analyzer)?;
    Ok(list)
}

/// What one analyzer is reported to the GC as. Its lattice and buffers grow
/// with the longest input it has seen and are private to sudachi.rs, so this
/// is the measured footprint after a few ordinary sentences, not an exact size.
const ANALYZER_BYTES: usize = 64 * 1024;

/// Inputs longer than this get an analyzer of their own kind. An analyzer's
/// lattice never shrinks, and clearing it costs time proportional to the
/// longest input it has seen, on every later call: one 40 KB document would
/// otherwise slow down every short sentence analyzed after it.
const LARGE_INPUT_BYTES: usize = 4 * 1024;

#[derive(Default)]
struct Idle {
    /// Analyzers that have only seen inputs up to `LARGE_INPUT_BYTES`.
    small: Vec<Analyzer>,
    large: Vec<Analyzer>,
}

impl Idle {
    fn for_input(&mut self, bytes: usize) -> &mut Vec<Analyzer> {
        if bytes > LARGE_INPUT_BYTES {
            &mut self.large
        } else {
            &mut self.small
        }
    }
}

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
    idle: Mutex<Idle>,
}

impl AnalyzerPool {
    fn idle(&self) -> MutexGuard<'_, Idle> {
        self.idle.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// An analyzer for an input of `bytes` bytes.
    fn check_out(&self, bytes: usize) -> Analyzer {
        let pooled = self.idle().for_input(bytes).pop();
        pooled.unwrap_or_else(|| {
            report_native_memory(ANALYZER_BYTES as isize);
            let mut analyzer = StatefulTokenizer::create(self.dict.clone(), self.debug, self.mode);
            analyzer.set_subset(self.subset);
            analyzer
        })
    }

    /// Returns an analyzer whose longest input so far was `bytes` bytes.
    fn check_in(&self, analyzer: Analyzer, bytes: usize) {
        self.idle().for_input(bytes).push(analyzer);
    }

    /// Drops an analyzer that must not be reused.
    fn discard(&self, analyzer: Analyzer) {
        drop(analyzer);
        report_native_memory(-(ANALYZER_BYTES as isize));
    }

    fn native_bytes(&self) -> usize {
        let idle = self.idle();
        (idle.small.len() + idle.large.len()) * ANALYZER_BYTES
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
                idle: Mutex::default(),
            },
            pos_table,
        }
    }

    /// Safe to call from any number of Ruby threads at once: each call works on
    /// its own analyzer, and only the analysis itself runs without the GVL.
    pub(crate) fn tokenize(&self, text: RString) -> Result<RbMorphemeList, Error> {
        let bytes = text.len();
        let mut analyzer = self.pool.check_out(bytes);
        if let Err(error) = push_utf8(text, analyzer.reset()) {
            self.pool.check_in(analyzer, bytes);
            return Err(error);
        }

        // The text has been copied into the analyzer, so nothing in here
        // refers to a Ruby object.
        let dict = &self.pool.dict;
        let analyzed = without_gvl(|| analyze(&mut analyzer, dict));
        let list = self.finish(analyzer, bytes, analyzed)?;
        Ok(self.wrap(list))
    }

    /// Tokenizes many texts with the GVL released once for all of them,
    /// instead of once per text. Worth it for many short texts tokenized from
    /// several threads, where re-acquiring the GVL after every sentence is
    /// what the threads end up waiting for.
    pub(crate) fn tokenize_batch(
        ruby: &Ruby,
        rb_self: &Self,
        texts: RArray,
    ) -> Result<RArray, Error> {
        let mut copies = Vec::with_capacity(texts.len());
        for text in texts {
            let mut copy = String::new();
            push_utf8(RString::try_convert(text)?, &mut copy)?;
            copies.push(copy);
        }
        let longest = copies.iter().map(String::len).max().unwrap_or(0);

        let mut analyzer = rb_self.pool.check_out(longest);
        let dict = &rb_self.pool.dict;
        let analyzed = without_gvl(|| {
            let mut lists = Vec::with_capacity(copies.len());
            for copy in &copies {
                analyzer.reset().push_str(copy);
                lists.push(analyze(&mut analyzer, dict)?);
            }
            Ok(lists)
        });
        let lists = rb_self.finish(analyzer, longest, analyzed)?;

        let results = ruby.ary_new_capa(lists.len());
        for list in lists {
            results.push(rb_self.wrap(list))?;
        }
        Ok(results)
    }

    /// Returns the analyzer to the pool and turns what happened without the
    /// GVL into a result or a Ruby error.
    fn finish<T>(
        &self,
        analyzer: Analyzer,
        longest_input: usize,
        analyzed: std::thread::Result<SudachiResult<T>>,
    ) -> Result<T, Error> {
        match analyzed {
            Ok(result) => {
                self.pool.check_in(analyzer, longest_input);
                result.map_err(tokenization_error)
            }
            // An analyzer that panicked mid-analysis is in an unknown state:
            // drop it rather than hand it to the next call.
            Err(panic) => {
                self.pool.discard(analyzer);
                Err(tokenization_error(format_args!(
                    "panic during tokenization: {}",
                    panic_message(&*panic)
                )))
            }
        }
    }

    fn wrap(&self, list: Analysis) -> RbMorphemeList {
        let path_cost = list.get_internal_cost();
        RbMorphemeList::new(list, self.pos_table, Some(path_cost))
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
