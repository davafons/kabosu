use std::fs::File;
use std::io::{BufWriter, Write};
use std::path::Path;

use magnus::Error;
use memmap2::Mmap;
use sudachi::dic::binary_loader::LoadedDictionary;
use sudachi::dic::build::DictBuilder;
use sudachi::error::{SudachiError, SudachiResult};

use crate::errors::{arg_error, dictionary_error};
use crate::nogvl::without_gvl;

/// Compiles user-dictionary CSV sources against one system dictionary, the
/// same way `sudachi ubuild` does. The result only loads alongside that exact
/// system dictionary: sudachi.rs 0.7 records which one it was built with.
pub(crate) fn build_user_dict(
    inputs: Vec<String>,
    system_dict: String,
    output: String,
    description: Option<String>,
) -> Result<(), Error> {
    if inputs.is_empty() {
        return Err(arg_error("inputs must name at least one CSV file"));
    }

    // Seconds of pure Rust against a large system dictionary: other threads
    // run meanwhile.
    without_gvl(|| {
        build(
            &inputs,
            &system_dict,
            &output,
            description.unwrap_or_default(),
        )
    })
    .map_err(|stopped| {
        stopped.into_error(|message| {
            dictionary_error(format_args!(
                "panic while building a user dictionary: {message}"
            ))
        })
    })?
    .map_err(dictionary_error)
}

fn build(
    inputs: &[String],
    system_dict: &str,
    output: &str,
    description: String,
) -> SudachiResult<()> {
    let context = |what: &str, path: &str| format!("cannot {what} {path}");

    let system_file = File::open(system_dict).map_err(|e| {
        SudachiError::from(e).with_context(context("open system dictionary", system_dict))
    })?;
    // SAFETY: read-only mapping that outlives every borrow made from it below.
    let system_data = unsafe { Mmap::map(&system_file) }?;
    let system = LoadedDictionary::load_system(&system_data)?;

    let mut builder = DictBuilder::new_user(&system);
    builder.set_description(description);
    for input in inputs {
        builder.read_lexicon(Path::new(input))?;
    }
    builder.resolve()?;

    let file = File::create(output)
        .map_err(|e| SudachiError::from(e).with_context(context("create", output)))?;
    let mut writer = BufWriter::new(file);
    builder.compile(&mut writer)?;
    writer.flush()?;
    Ok(())
}
