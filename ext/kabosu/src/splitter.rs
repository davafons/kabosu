use magnus::value::ReprValue;
use magnus::{Error, RArray, Ruby, TryConvert, Value};
use sudachi::config::Config;
use sudachi::dic::dictionary::JapaneseDictionary;
use sudachi::error::SudachiResult;
use sudachi::sentence_splitter::{SentenceSplitter, SplitSentences};

use crate::dictionary::{Dict, RbDictionary};
use crate::errors::{arg_error, panic_message, sentence_split_error};
use crate::nogvl::without_gvl;

struct SentenceChunk {
    start: usize,
    end: usize,
    sentence: String,
}

/// The dictionary consulted so that a boundary never falls inside a word.
enum Checker {
    None,
    /// An already loaded dictionary.
    Loaded(Dict),
    /// A system dictionary to load for this call.
    Path(String),
}

impl Checker {
    fn from_value(value: Option<Value>) -> Result<Self, Error> {
        let Some(value) = value.filter(|value| !value.is_nil()) else {
            return Ok(Self::None);
        };
        if let Ok(dictionary) = <&RbDictionary>::try_convert(value) {
            return Ok(Self::Loaded(dictionary.shared()));
        }
        String::try_convert(value)
            .map(Self::Path)
            .map_err(|_| arg_error("dictionary must be a Kabosu::Dictionary or a path"))
    }
}

fn split(text: &str, limit: Option<usize>, checker: &Checker) -> SudachiResult<Vec<SentenceChunk>> {
    let splitter = match limit {
        Some(limit) => SentenceSplitter::with_limit(limit),
        None => SentenceSplitter::new(),
    };
    let chunk = |(range, sentence): (std::ops::Range<usize>, &str)| SentenceChunk {
        start: range.start,
        end: range.end,
        sentence: sentence.to_string(),
    };

    Ok(match checker {
        Checker::None => splitter.split(text).map(chunk).collect(),
        Checker::Loaded(dict) => {
            let splitter = splitter.with_checker(dict.lexicon());
            splitter.split(text).map(chunk).collect()
        }
        Checker::Path(path) => {
            let cfg = Config::new(None, None, Some(path.into()))?;
            let dict = JapaneseDictionary::from_cfg(&cfg)?;
            let splitter = splitter.with_checker(dict.lexicon());
            splitter.split(text).map(chunk).collect()
        }
    })
}

/// Splits `text` into sentences, with the GVL released. Answers with the
/// sentences, or with `[start, end, sentence]` triples (byte offsets) when
/// `with_ranges` is set.
pub(crate) fn split_sentences(
    ruby: &Ruby,
    text: String,
    limit: Option<usize>,
    checker: Option<Value>,
    with_ranges: bool,
) -> Result<RArray, Error> {
    let checker = Checker::from_value(checker)?;
    let chunks = without_gvl(|| split(&text, limit, &checker))
        .map_err(|panic| {
            sentence_split_error(format_args!(
                "panic during sentence split: {}",
                panic_message(&*panic)
            ))
        })?
        .map_err(sentence_split_error)?;

    let result = ruby.ary_new_capa(chunks.len());
    for chunk in chunks {
        let sentence = ruby.str_new(&chunk.sentence);
        if with_ranges {
            result.push((chunk.start, chunk.end, sentence))?;
        } else {
            result.push(sentence)?;
        }
    }
    Ok(result)
}
