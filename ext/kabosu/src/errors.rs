//! The `Kabosu::Error` hierarchy. The classes are defined here, by the
//! extension, so native code raises the right one itself; nothing downstream
//! has to guess a class from an error message.

use std::fmt::Display;

use magnus::value::Lazy;
use magnus::{Error, ExceptionClass, Module, RModule, Ruby};
use sudachi::dic::description::DescriptionError;
use sudachi::error::SudachiError;

fn kabosu_class(ruby: &Ruby, name: &str) -> ExceptionClass {
    ruby.class_object()
        .const_get::<_, RModule>("Kabosu")
        .and_then(|module| module.const_get(name))
        .unwrap_or_else(|_| panic!("Kabosu::{name} is not defined"))
}

static ERROR: Lazy<ExceptionClass> = Lazy::new(|ruby| kabosu_class(ruby, "Error"));
static CONFIG_ERROR: Lazy<ExceptionClass> = Lazy::new(|ruby| kabosu_class(ruby, "ConfigError"));
static DICTIONARY_ERROR: Lazy<ExceptionClass> =
    Lazy::new(|ruby| kabosu_class(ruby, "DictionaryError"));
static LOOKUP_ERROR: Lazy<ExceptionClass> = Lazy::new(|ruby| kabosu_class(ruby, "LookupError"));
static TOKENIZATION_ERROR: Lazy<ExceptionClass> =
    Lazy::new(|ruby| kabosu_class(ruby, "TokenizationError"));
static SENTENCE_SPLIT_ERROR: Lazy<ExceptionClass> =
    Lazy::new(|ruby| kabosu_class(ruby, "SentenceSplitError"));

pub(crate) fn define_classes(ruby: &Ruby, module: RModule) -> Result<(), Error> {
    let base = module.define_error("Error", ruby.exception_standard_error())?;
    for name in [
        "ConfigError",
        "DictionaryError",
        "LookupError",
        "TokenizationError",
        "SentenceSplitError",
    ] {
        module.define_error(name, base)?;
    }
    Ok(())
}

fn raise(class: &'static Lazy<ExceptionClass>, msg: impl Display) -> Error {
    let ruby = Ruby::get().expect("errors are only built while holding the GVL");
    Error::new(ruby.get_inner(class), msg.to_string())
}

pub(crate) fn arg_error(msg: impl Display) -> Error {
    let ruby = Ruby::get().expect("errors are only built while holding the GVL");
    Error::new(ruby.exception_arg_error(), msg.to_string())
}

/// A failure with no more specific class, e.g. while normalizing text.
pub(crate) fn kabosu_error(msg: impl Display) -> Error {
    raise(&ERROR, msg)
}

pub(crate) fn config_error(msg: impl Display) -> Error {
    raise(&CONFIG_ERROR, msg)
}

pub(crate) fn dictionary_error(msg: impl Display) -> Error {
    raise(&DICTIONARY_ERROR, msg)
}

pub(crate) fn lookup_error(msg: impl Display) -> Error {
    raise(&LOOKUP_ERROR, msg)
}

pub(crate) fn tokenization_error(msg: impl Display) -> Error {
    raise(&TOKENIZATION_ERROR, msg)
}

pub(crate) fn sentence_split_error(msg: impl Display) -> Error {
    raise(&SENTENCE_SPLIT_ERROR, msg)
}

/// The error under any `with_context` wrappers.
fn root_cause(error: &SudachiError) -> &SudachiError {
    match error {
        SudachiError::ErrWithContext { cause, .. } => root_cause(cause),
        other => other,
    }
}

/// Classifies a failure to load a dictionary. `dict_from_config` says the
/// system dictionary path was taken from the config file rather than given
/// explicitly, in which case a dictionary that cannot be loaded is the
/// config's fault.
pub(crate) fn dictionary_load_error(error: &SudachiError, dict_from_config: bool) -> Error {
    match root_cause(error) {
        SudachiError::ConfigError(_) => config_error(error),
        SudachiError::InvalidDescription(DescriptionError::V0Version) => dictionary_error(format!(
            "{error}: a system or user dictionary is in the pre-V1 format, which sudachi.rs 0.7+ \
             cannot read. Install a current SudachiDict (rake kabosu:install) and rebuild user \
             dictionaries against it."
        )),
        _ if dict_from_config => config_error(error),
        _ => dictionary_error(error),
    }
}

/// The message of a caught panic, for errors raised in its place.
pub(crate) fn panic_message(payload: &(dyn std::any::Any + Send)) -> &str {
    if let Some(s) = payload.downcast_ref::<&str>() {
        s
    } else if let Some(s) = payload.downcast_ref::<String>() {
        s
    } else {
        "unknown panic"
    }
}

/// Runs `func`, turning a panic into an error message instead of letting
/// magnus raise it as an unrescuable `fatal`.
pub(crate) fn catch_panic<T>(doing: &str, func: impl FnOnce() -> T) -> Result<T, String> {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(func))
        .map_err(|panic| format!("panic while {doing}: {}", panic_message(&*panic)))
}
