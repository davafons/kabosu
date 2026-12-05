use magnus::{prelude::*, Error, RArray, RString, Ruby, Symbol, Value};
use sudachi::analysis::Mode;
use sudachi::dic::subset::InfoSubset;

use crate::errors::arg_error;

/// The name a Symbol or String argument spells, lower-cased.
fn option_name(value: Value) -> Option<String> {
    let name = match Symbol::from_value(value) {
        Some(symbol) => symbol.name().ok()?.into_owned(),
        None => RString::from_value(value)?.to_string().ok()?,
    };
    Some(name.to_ascii_lowercase())
}

/// A split mode from `:a`/`:b`/`:c`, in either case, as a Symbol or a String.
/// `nil` is the default, mode C.
pub(crate) fn parse_mode(value: Option<Value>) -> Result<Mode, Error> {
    let Some(value) = value.filter(|value| !value.is_nil()) else {
        return Ok(Mode::C);
    };
    match option_name(value).as_deref() {
        Some("a") => Ok(Mode::A),
        Some("b") => Ok(Mode::B),
        Some("c") => Ok(Mode::C),
        _ => Err(arg_error(format_args!(
            "invalid mode {}; expected :a, :b or :c",
            value.inspect()
        ))),
    }
}

pub(crate) fn mode_symbol(ruby: &Ruby, mode: Mode) -> Symbol {
    ruby.to_symbol(match mode {
        Mode::A => "a",
        Mode::B => "b",
        Mode::C => "c",
    })
}

/// The word-info fields a tokenizer can be limited to: the name `fields`
/// reports each one as, the other spellings accepted for it (SudachiPy's
/// among them), and the sudachi.rs flag.
const FIELDS: &[(&str, &[&str], InfoSubset)] = &[
    ("surface", &["headword"], InfoSubset::HEADWORD),
    ("pos_id", &["pos", "part_of_speech"], InfoSubset::POS_ID),
    (
        "normalized_form",
        &["normalized"],
        InfoSubset::NORMALIZED_FORM,
    ),
    (
        "dictionary_form",
        &["dictionary", "dictionary_form_word_id"],
        InfoSubset::DICTIONARY_FORM,
    ),
    ("reading_form", &["reading"], InfoSubset::READING_FORM),
    (
        "head_word_length",
        &["index_form_length"],
        InfoSubset::INDEX_FORM_LENGTH,
    ),
    ("split_a", &[], InfoSubset::SPLIT_A),
    ("split_b", &[], InfoSubset::SPLIT_B),
    ("split_c", &[], InfoSubset::SPLIT_C),
    ("word_structure", &[], InfoSubset::WORD_STRUCTURE),
    (
        "synonym_group_ids",
        &["synonym_group_id"],
        InfoSubset::SYNONYM_GROUP_IDS,
    ),
    ("user_data", &[], InfoSubset::USER_DATA),
];

fn field_flag(name: &str) -> Option<InfoSubset> {
    FIELDS
        .iter()
        .find(|(canonical, aliases, _)| *canonical == name || aliases.contains(&name))
        .map(|(_, _, flag)| *flag)
}

/// The fields to load, from an Array of Symbols or Strings in either case.
/// `nil` loads everything.
pub(crate) fn parse_subset(value: Option<Value>) -> Result<InfoSubset, Error> {
    let Some(value) = value.filter(|value| !value.is_nil()) else {
        return Ok(InfoSubset::all());
    };
    let fields = RArray::from_value(value)
        .ok_or_else(|| arg_error("fields must be an Array of Symbols or Strings, or nil"))?;

    let mut subset = InfoSubset::empty();
    for field in fields {
        let flag = option_name(field).as_deref().and_then(field_flag);
        subset |= flag.ok_or_else(|| {
            let known: Vec<&str> = FIELDS.iter().map(|(name, _, _)| *name).collect();
            arg_error(format_args!(
                "unknown field {}; expected one of: {}",
                field.inspect(),
                known.join(", ")
            ))
        })?;
    }
    Ok(subset.normalize())
}

/// The names of the fields in `subset`, as Symbols that `parse_subset` reads
/// back to the same subset.
pub(crate) fn subset_to_array(ruby: &Ruby, subset: InfoSubset) -> Result<RArray, Error> {
    let names = ruby.ary_new();
    for (name, _, flag) in FIELDS {
        if subset.contains(*flag) {
            names.push(ruby.to_symbol(name))?;
        }
    }
    Ok(names)
}

pub(crate) fn parse_user_dicts(value: Option<Value>) -> Result<Vec<String>, Error> {
    let Some(value) = value else {
        return Ok(Vec::new());
    };

    if value.is_nil() {
        return Ok(Vec::new());
    }

    let ary = RArray::try_convert(value)
        .map_err(|_| arg_error("user_dicts must be an Array (of String) or nil"))?;

    let mut user_dicts = Vec::with_capacity(ary.len());
    // SAFETY: we only read the array values while it is live on this stack frame.
    for &raw in unsafe { ary.as_slice() } {
        let path = String::try_convert(raw)
            .map_err(|_| arg_error("user_dicts must contain only String values"))?;
        user_dicts.push(path);
    }

    Ok(user_dicts)
}

/// Appends a Ruby String to `out` as UTF-8: copied as is when it already is
/// valid UTF-8, transcoded when it is in another encoding. Invalid bytes and
/// binary Strings raise `EncodingError`.
pub(crate) fn push_utf8(text: RString, out: &mut String) -> Result<(), Error> {
    // SAFETY: the borrowed &str is copied before any Ruby code can run.
    match unsafe { text.test_as_str() } {
        Some(utf8) => out.push_str(utf8),
        None => out.push_str(&text.to_string()?),
    }
    Ok(())
}
