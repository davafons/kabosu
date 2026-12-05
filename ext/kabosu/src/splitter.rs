use magnus::{Error, RArray, Ruby};
use sudachi::config::Config;
use sudachi::dic::dictionary::JapaneseDictionary;
use sudachi::error::SudachiResult;
use sudachi::sentence_splitter::{SentenceSplitter, SplitSentences};

use crate::errors::{panic_message, sentence_split_error};
use crate::nogvl::without_gvl;

struct SentenceChunk {
    start: usize,
    end: usize,
    sentence: String,
}

fn split(
    text: &str,
    limit: Option<usize>,
    dict_path: Option<&str>,
) -> SudachiResult<Vec<SentenceChunk>> {
    let splitter = match limit {
        Some(limit) => SentenceSplitter::with_limit(limit),
        None => SentenceSplitter::new(),
    };
    let chunk = |(range, sentence): (std::ops::Range<usize>, &str)| SentenceChunk {
        start: range.start,
        end: range.end,
        sentence: sentence.to_string(),
    };

    match dict_path {
        Some(path) => {
            let cfg = Config::new(None, None, Some(path.into()))?;
            let dict = JapaneseDictionary::from_cfg(&cfg)?;
            let splitter = splitter.with_checker(dict.lexicon());
            Ok(splitter.split(text).map(chunk).collect())
        }
        None => Ok(splitter.split(text).map(chunk).collect()),
    }
}

fn split_sentences_impl(
    text: String,
    limit: Option<usize>,
    dict_path: Option<String>,
    with_ranges: bool,
) -> Result<RArray, Error> {
    let chunks = without_gvl(|| split(&text, limit, dict_path.as_deref()))
        .map_err(|panic| {
            sentence_split_error(format_args!(
                "panic during sentence split: {}",
                panic_message(&*panic)
            ))
        })?
        .map_err(sentence_split_error)?;

    let ruby = Ruby::get().unwrap();
    let result = ruby.ary_new_capa(chunks.len());
    for chunk in chunks {
        if with_ranges {
            let entry = ruby.ary_new_capa(3);
            entry.push(chunk.start)?;
            entry.push(chunk.end)?;
            entry.push(ruby.str_new(&chunk.sentence))?;
            result.push(entry)?;
        } else {
            result.push(ruby.str_new(&chunk.sentence))?;
        }
    }

    Ok(result)
}

pub(crate) fn split_sentences(
    text: String,
    limit: Option<usize>,
    dict_path: Option<String>,
) -> Result<RArray, Error> {
    split_sentences_impl(text, limit, dict_path, false)
}

pub(crate) fn split_sentences_with_ranges(
    text: String,
    limit: Option<usize>,
    dict_path: Option<String>,
) -> Result<RArray, Error> {
    split_sentences_impl(text, limit, dict_path, true)
}
