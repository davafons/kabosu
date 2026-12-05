//! Ruby bindings for sudachi.rs.
//!
//! # Threads
//!
//! Everything here runs while holding the GVL, except the closures handed to
//! `nogvl::without_gvl`: the analysis in `Tokenizer#tokenize`, the lexicon scan
//! in `Dictionary#lookup_all_entries` and sentence splitting. Those closures
//! see only Rust data that is either exclusively theirs (an analyzer checked
//! out of its pool, an owned `String`) or immutable and `Sync` (the
//! dictionary), and never a Ruby object: `without_gvl` requires `Send`, which
//! magnus values are not.
//!
//! Two types are `!Sync` on purpose and rely on the GVL instead:
//! `RbMorphemeList` (sudachi.rs shares its input buffer through an `Rc`) and
//! `RbMorpheme` (its String caches are `OnceCell`s). Both are only reachable
//! through Ruby objects, so only one thread touches them at a time.
//!
//! The extension is deliberately NOT marked Ractor-safe: without a GVL shared
//! by all callers the paragraph above stops being true. Ruby therefore raises
//! `Ractor::UnsafeError` when a non-main Ractor calls in.

// sudachi::error::SudachiError is a large external enum; boxing it to satisfy
// clippy::result_large_err would churn Result signatures throughout the crate
// for no real benefit on these cold error paths.
#![allow(clippy::result_large_err)]

mod dictionary;
mod errors;
mod grouping;
mod morpheme;
mod morpheme_list;
mod nogvl;
mod parsing;
mod splitter;
mod tokenizer;
mod user_dict;

use magnus::{function, method, Error, Module, Object, Ruby};

use dictionary::RbDictionary;
use morpheme::RbMorpheme;
use morpheme_list::RbMorphemeList;
use splitter::split_sentences;

use tokenizer::RbTokenizer;

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    let module = ruby.define_module("Kabosu")?;
    errors::define_classes(ruby, module)?;

    module.define_module_function("_split_sentences", function!(split_sentences, 4))?;

    module.define_module_function("_build_user_dict", function!(user_dict::build_user_dict, 4))?;

    // Methods named with a leading underscore are the native halves of
    // public methods that lib/kabosu.rb defines with keyword arguments and
    // argument checks. Ruby makes them private.

    // Kabosu::Dictionary
    let dict_class = module.define_class("Dictionary", ruby.class_object())?;
    dict_class.define_singleton_method("_new", function!(RbDictionary::new, 3))?;
    dict_class.define_method("_tokenizer", method!(RbDictionary::tokenizer, 3))?;
    dict_class.define_method("_lookup", method!(RbDictionary::lookup, 1))?;
    dict_class.define_method("_each_entry", method!(RbDictionary::each_entry, 0))?;
    dict_class.define_method(
        "_lookup_all_entries",
        method!(RbDictionary::lookup_all_entries, 1),
    )?;
    dict_class.define_method("_oov_morpheme", method!(RbDictionary::oov_morpheme, 5))?;
    dict_class.define_method("normalize", method!(RbDictionary::normalize, 1))?;
    dict_class.define_method("pos_list", method!(RbDictionary::pos_list, 0))?;
    dict_class.define_method("pos_of", method!(RbDictionary::pos_of, 1))?;

    // Kabosu::NativeMorphemeList: one analysis result, wrapped by the Ruby
    // Kabosu::MorphemeList.
    let list_class = module.define_class("NativeMorphemeList", ruby.class_object())?;
    list_class.define_method("size", method!(RbMorphemeList::size, 0))?;
    list_class.define_method("internal_cost", method!(RbMorphemeList::internal_cost, 0))?;
    list_class.define_method("morpheme_at", method!(RbMorphemeList::morpheme_at, 1))?;
    list_class.define_method("morphemes", method!(RbMorphemeList::morphemes, 0))?;
    list_class.define_method("surfaces", method!(RbMorphemeList::surfaces, 0))?;
    list_class.define_method("reading_forms", method!(RbMorphemeList::reading_forms, 0))?;
    list_class.define_method(
        "dictionary_forms",
        method!(RbMorphemeList::dictionary_forms, 0),
    )?;
    list_class.define_method(
        "normalized_forms",
        method!(RbMorphemeList::normalized_forms, 0),
    )?;
    list_class.define_method(
        "parts_of_speech",
        method!(RbMorphemeList::parts_of_speech, 0),
    )?;
    list_class.define_method("total_costs", method!(RbMorphemeList::total_costs, 0))?;
    list_class.define_method(
        "group_morphemes",
        method!(RbMorphemeList::group_morphemes, 0),
    )?;

    // Kabosu::Tokenizer
    let tok_class = module.define_class("Tokenizer", ruby.class_object())?;
    tok_class.define_method("_tokenize", method!(RbTokenizer::tokenize, 1))?;
    tok_class.define_method("_tokenize_batch", method!(RbTokenizer::tokenize_batch, 1))?;
    tok_class.define_method("mode", method!(RbTokenizer::mode, 0))?;
    tok_class.define_method("fields", method!(RbTokenizer::fields, 0))?;
    tok_class.define_method("debug?", method!(RbTokenizer::is_debug, 0))?;

    // Kabosu::Morpheme
    let morph_class = module.define_class("Morpheme", ruby.class_object())?;
    morph_class.define_method("surface", method!(RbMorpheme::surface, 0))?;
    // SudachiPy's name for the surface before any projection. kabosu has no
    // projections, so it is the surface.
    morph_class.define_method("raw_surface", method!(RbMorpheme::surface, 0))?;
    morph_class.define_method("part_of_speech", method!(RbMorpheme::part_of_speech, 0))?;
    morph_class.define_method(
        "part_of_speech_id",
        method!(RbMorpheme::part_of_speech_id, 0),
    )?;
    morph_class.define_method("dictionary_form", method!(RbMorpheme::dictionary_form, 0))?;
    morph_class.define_method("normalized_form", method!(RbMorpheme::normalized_form, 0))?;
    morph_class.define_method("reading_form", method!(RbMorpheme::reading_form, 0))?;
    morph_class.define_method("oov?", method!(RbMorpheme::is_oov, 0))?;
    morph_class.define_method("dictionary_id", method!(RbMorpheme::dictionary_id, 0))?;
    morph_class.define_method("word_id", method!(RbMorpheme::word_id, 0))?;
    morph_class.define_method(
        "dictionary_form_word_id",
        method!(RbMorpheme::dictionary_form_word_id, 0),
    )?;
    morph_class.define_method("head_word_length", method!(RbMorpheme::head_word_length, 0))?;
    morph_class.define_method("begin", method!(RbMorpheme::begin, 0))?;
    morph_class.define_method("end", method!(RbMorpheme::end, 0))?;
    morph_class.define_method("begin_c", method!(RbMorpheme::begin_c, 0))?;
    morph_class.define_method("end_c", method!(RbMorpheme::end_c, 0))?;
    morph_class.define_method(
        "synonym_group_ids",
        method!(RbMorpheme::synonym_group_ids, 0),
    )?;
    morph_class.define_method("a_unit_split", method!(RbMorpheme::a_unit_split, 0))?;
    morph_class.define_method("b_unit_split", method!(RbMorpheme::b_unit_split, 0))?;
    morph_class.define_method("c_unit_split", method!(RbMorpheme::c_unit_split, 0))?;
    morph_class.define_method("word_structure", method!(RbMorpheme::word_structure, 0))?;
    morph_class.define_method("user_data", method!(RbMorpheme::user_data, 0))?;
    morph_class.define_method(
        "dictionary_form_morpheme",
        method!(RbMorpheme::dictionary_form_morpheme, 0),
    )?;
    morph_class.define_method(
        "normalized_form_morpheme",
        method!(RbMorpheme::normalized_form_morpheme, 0),
    )?;
    morph_class.define_method("total_cost", method!(RbMorpheme::total_cost, 0))?;
    morph_class.define_method("system?", method!(RbMorpheme::is_system, 0))?;
    morph_class.define_method("user?", method!(RbMorpheme::is_user, 0))?;
    morph_class.define_method("_split", method!(RbMorpheme::split, 2))?;
    morph_class.define_method("length", method!(RbMorpheme::length, 0))?;
    morph_class.define_method("==", method!(RbMorpheme::is_equal, 1))?;
    morph_class.define_method("eql?", method!(RbMorpheme::is_equal, 1))?;
    morph_class.define_method("hash", method!(RbMorpheme::hash, 0))?;
    morph_class.define_method("inspect", method!(RbMorpheme::inspect, 0))?;
    morph_class.define_method("to_s", method!(RbMorpheme::surface, 0))?;

    Ok(())
}
