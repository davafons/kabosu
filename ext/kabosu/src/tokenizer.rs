use magnus::{gc, DataTypeFunctions, Error, RArray, RString, Ruby, Symbol, TryConvert, TypedData};
use std::mem::size_of;
use std::sync::{Mutex, MutexGuard, PoisonError};
use sudachi::analysis::mlist::MorphemeList;
use sudachi::analysis::stateful_tokenizer::StatefulTokenizer;
use sudachi::analysis::Mode;
use sudachi::dic::subset::InfoSubset;
use sudachi::error::{SudachiError, SudachiResult};

use crate::dictionary::{Dict, PosTable};
use crate::errors::tokenization_error;
use crate::morpheme_list::{Analysis, RbMorphemeList};
use crate::nogvl::{report_native_memory, without_gvl, Stopped};
use crate::parsing::{mode_symbol, push_utf8, subset_to_array};

/// The longest input sudachi.rs accepts, in bytes of UTF-8: its offsets are
/// 16 bits wide.
const MAX_INPUT_BYTES: usize = u16::MAX as usize / 4 * 3;

/// Inputs longer than this get an analyzer of their own kind. An analyzer's
/// lattice never shrinks, and clearing it costs time proportional to the
/// longest input it has seen, on every later call: one 40 KB document would
/// otherwise slow down every short sentence analyzed after it.
const LARGE_INPUT_BYTES: usize = 4 * 1024;

/// How much text `tokenize_batch` analyzes before taking the GVL back to let
/// Ruby deliver a pending `Timeout`, `Thread#kill` or signal: a few tens of
/// milliseconds of work.
const BATCH_CHUNK_BYTES: usize = 64 * 1024;

/// What an analyzer is reported to the GC as: its lattice and buffers are
/// private to sudachi.rs and grow with the longest input it has seen, so this
/// is an estimate fitted to measurements (about 60 KB after short sentences,
/// about 11 MB after a 45 KB document), not an exact size.
const ANALYZER_BASE_BYTES: usize = 48 * 1024;
const ANALYZER_BYTES_PER_INPUT_BYTE: usize = 240;

/// The text of `text` when it has to be transcoded to UTF-8, `None` when it
/// already is UTF-8.
fn transcoded(text: RString) -> Result<Option<String>, Error> {
    // SAFETY: the borrowed &str is dropped before any Ruby code can run.
    if unsafe { text.test_as_str() }.is_some() {
        Ok(None)
    } else {
        text.to_string().map(Some)
    }
}

/// Refuses input sudachi.rs would refuse, before any of it is copied into an
/// analyzer that would keep the buffer.
fn check_length(bytes: usize) -> Result<(), Error> {
    if bytes > MAX_INPUT_BYTES {
        return Err(tokenization_error(SudachiError::InputTooLong(
            bytes,
            MAX_INPUT_BYTES,
        )));
    }
    Ok(())
}

struct Analyzer {
    inner: StatefulTokenizer<Dict>,
    /// The longest input this analyzer has been given, in bytes.
    longest: usize,
    /// What the GC has been told this analyzer holds.
    reported: usize,
}

impl Analyzer {
    /// Replaces the text to analyze.
    fn load(&mut self, text: &str) {
        self.longest = self.longest.max(text.len());
        self.inner.reset().push_str(text);
    }

    /// Analyzes the loaded text and moves the result out. Runs without the
    /// GVL: the list it makes is not shared with anything until it is handed
    /// back to the calling thread.
    fn analyze(&mut self, dict: &Dict) -> SudachiResult<Analysis> {
        self.inner.do_tokenize()?;
        let mut list = MorphemeList::empty(dict.clone());
        list.collect_results(&mut self.inner)?;
        Ok(list)
    }

    fn estimated_bytes(&self) -> usize {
        ANALYZER_BASE_BYTES + self.longest * ANALYZER_BYTES_PER_INPUT_BYTE
    }

    /// Brings what the GC has been told up to date. Needs the GVL.
    fn report(&mut self) {
        let estimate = self.estimated_bytes();
        if estimate != self.reported {
            report_native_memory(estimate as isize - self.reported as isize);
            self.reported = estimate;
        }
    }
}

/// Dropped only while holding the GVL: by the pool, or by a call that got
/// it back from `without_gvl`.
impl Drop for Analyzer {
    fn drop(&mut self) {
        report_native_memory(-(self.reported as isize));
    }
}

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
            let mut inner = StatefulTokenizer::create(self.dict.clone(), self.debug, self.mode);
            inner.set_subset(self.subset);
            let mut analyzer = Analyzer {
                inner,
                longest: 0,
                reported: 0,
            };
            analyzer.report();
            analyzer
        })
    }

    fn check_in(&self, mut analyzer: Analyzer) {
        analyzer.report();
        let longest = analyzer.longest;
        self.idle().for_input(longest).push(analyzer);
    }

    fn native_bytes(&self) -> usize {
        let idle = self.idle();
        let reported = |analyzers: &[Analyzer]| -> usize {
            analyzers.iter().map(|analyzer| analyzer.reported).sum()
        };
        reported(&idle.small) + reported(&idle.large)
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
        let transcoded = transcoded(text)?;
        let bytes = transcoded.as_ref().map_or(text.len(), String::len);
        check_length(bytes)?;

        let mut analyzer = self.pool.check_out(bytes);
        match &transcoded {
            Some(utf8) => analyzer.load(utf8),
            // SAFETY: the borrowed &str is copied before any Ruby code runs.
            None => analyzer.load(unsafe { text.as_str() }?),
        }

        // The text has been copied into the analyzer, so nothing in here
        // refers to a Ruby object.
        let dict = &self.pool.dict;
        let analyzed = without_gvl(|| analyzer.analyze(dict));
        let list = self.finish([analyzer], analyzed)?;
        Ok(self.wrap(list))
    }

    /// Tokenizes many texts with the GVL released once per
    /// `BATCH_CHUNK_BYTES` of text, instead of once per text. Worth it for
    /// many short texts tokenized from several threads, where re-acquiring
    /// the GVL after every sentence is what the threads end up waiting for.
    pub(crate) fn tokenize_batch(
        ruby: &Ruby,
        rb_self: &Self,
        texts: RArray,
    ) -> Result<RArray, Error> {
        let mut copies = Vec::with_capacity(texts.len());
        for text in texts {
            let mut copy = String::new();
            push_utf8(RString::try_convert(text)?, &mut copy)?;
            check_length(copy.len())?;
            copies.push(copy);
        }

        // One analyzer per size class in use, so a long text in the batch
        // does not put the short ones on a large lattice.
        let is_large = |copy: &String| copy.len() > LARGE_INPUT_BYTES;
        let pool = &rb_self.pool;
        let mut small = (copies.iter().any(|copy| !is_large(copy))).then(|| pool.check_out(0));
        let mut large = (copies.iter().any(is_large)).then(|| pool.check_out(usize::MAX));

        let results = ruby.ary_new_capa(copies.len());
        let mut rest = copies.as_slice();
        while !rest.is_empty() {
            let mut bytes = 0;
            let count = rest
                .iter()
                .take_while(|copy| {
                    let fits = bytes < BATCH_CHUNK_BYTES;
                    bytes += copy.len();
                    fits
                })
                .count();
            let (chunk, later) = rest.split_at(count);
            rest = later;

            let dict = &pool.dict;
            let analyzed = without_gvl(|| {
                let mut lists = Vec::with_capacity(chunk.len());
                for copy in chunk {
                    let analyzer = if is_large(copy) {
                        &mut large
                    } else {
                        &mut small
                    };
                    let analyzer = analyzer.as_mut().expect("checked out for this size class");
                    analyzer.load(copy);
                    lists.push(analyzer.analyze(dict)?);
                }
                Ok(lists)
            });
            let stopped = analyzed.as_ref().map_or(true, |lists| lists.is_err());
            let analyzers = if stopped || rest.is_empty() {
                small.take().into_iter().chain(large.take())
            } else {
                None.into_iter().chain(None)
            };
            for list in rb_self.finish(analyzers, analyzed)? {
                results.push(rb_self.wrap(list))?;
            }
        }
        Ok(results)
    }

    /// Returns the analyzers to the pool and turns what happened without the
    /// GVL into a result or a Ruby error.
    fn finish<T>(
        &self,
        analyzers: impl IntoIterator<Item = Analyzer>,
        analyzed: Result<SudachiResult<T>, Stopped>,
    ) -> Result<T, Error> {
        match analyzed {
            Ok(result) => {
                analyzers.into_iter().for_each(|a| self.pool.check_in(a));
                result.map_err(tokenization_error)
            }
            // The analysis ran to its end, or never started: either way the
            // analyzers are in a state the next call can reset.
            Err(stopped @ Stopped::Raised(_)) => {
                analyzers.into_iter().for_each(|a| self.pool.check_in(a));
                Err(stopped.into_error(|_| unreachable!("not a panic")))
            }
            // An analyzer that panicked mid-analysis is in an unknown state:
            // drop it rather than hand it to the next call.
            Err(stopped @ Stopped::Panic(_)) => {
                analyzers.into_iter().for_each(drop);
                Err(stopped.into_error(|message| {
                    tokenization_error(format_args!("panic during tokenization: {message}"))
                }))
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
