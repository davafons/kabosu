use magnus::value::{Opaque, ReprValue};
use magnus::{gc, DataTypeFunctions, Error, Integer, RArray, RString, Ruby, TypedData, Value};
use std::mem::size_of;
use std::path::Path;
use std::sync::Arc;
use sudachi::analysis::mlist::MorphemeList;
use sudachi::analysis::node::ResultNode;
use sudachi::analysis::Node;
use sudachi::config::{Config, ConfigBuilder};
use sudachi::dic::dictionary::JapaneseDictionary;
use sudachi::dic::subset::InfoSubset;
use sudachi::dic::word_id::WordId;
use sudachi::dic::DictionaryAccess;
use sudachi::error::SudachiResult;
use sudachi::input_text::InputBuffer;
use sudachi::text_normalizer::TextNormalizer;

use crate::errors::{
    arg_error, config_error, dictionary_error, dictionary_load_error, kabosu_error, lookup_error,
};
use crate::morpheme::{Entry, RbMorpheme};
use crate::morpheme_list::RbMorphemeList;
use crate::nogvl::without_gvl;
use crate::parsing::{parse_mode, parse_subset, push_utf8};
use crate::tokenizer::RbTokenizer;

fn build_dictionary_config(
    config_path: Option<String>,
    system_dict_path: Option<String>,
    user_dicts: Vec<String>,
) -> Result<Config, Error> {
    let mut builder =
        ConfigBuilder::from_opt_file(config_path.as_deref().map(Path::new)).map_err(|e| {
            config_error(format_args!(
                "{}: {e}",
                config_path.as_deref().unwrap_or("default config")
            ))
        })?;

    if let Some(system_dict_path) = system_dict_path {
        builder = builder.system_dict(system_dict_path);
    }

    for user_dict in user_dicts {
        builder = builder.user_dict(user_dict);
    }

    // sudachi.rs 0.7 embeds char.def and friends but only consults them when
    // asked, so a config that names no resource directory still resolves.
    Ok(builder.push_embedded().build())
}

/// Every part of speech of a dictionary as a frozen Ruby Array of frozen
/// Arrays of frozen Strings, indexed by POS id. Built once per dictionary and
/// shared by reference with everything made from it, so a morpheme's
/// `part_of_speech` is an array lookup and can never be another dictionary's.
#[derive(Clone, Copy)]
pub(crate) struct PosTable(Opaque<RArray>);

impl PosTable {
    fn build(ruby: &Ruby, dict: &JapaneseDictionary) -> Result<Self, Error> {
        let pos_list = &dict.grammar().pos_list;
        let table = ruby.ary_new_capa(pos_list.len());
        for pos in pos_list.iter() {
            let components = ruby.ary_new_capa(pos.len());
            for component in pos.iter() {
                // Interned, so the few hundred POS share their component Strings.
                components.push(ruby.str_new(component).to_interned_str())?;
            }
            components.freeze();
            table.push(components)?;
        }
        table.freeze();
        Ok(Self(Opaque::from(table)))
    }

    pub(crate) fn get(&self, ruby: &Ruby, pos_id: u16) -> Result<RArray, Error> {
        ruby.get_inner(self.0).entry(pos_id as isize)
    }

    fn array(&self, ruby: &Ruby) -> RArray {
        ruby.get_inner(self.0)
    }

    pub(crate) fn mark(&self, marker: &gc::Marker) {
        marker.mark(self.0);
    }
}

/// The dictionary handle everything native shares.
pub(crate) type Dict = Arc<JapaneseDictionary>;

#[derive(TypedData)]
#[magnus(class = "Kabosu::Dictionary", mark, size, free_immediately)]
pub(crate) struct RbDictionary {
    inner: Dict,
    pos_table: PosTable,
}

impl DataTypeFunctions for RbDictionary {
    fn mark(&self, marker: &gc::Marker) {
        self.pos_table.mark(marker);
    }

    // The dictionary files themselves are memory-mapped, not allocated.
    fn size(&self) -> usize {
        size_of::<Self>() + size_of::<JapaneseDictionary>()
    }
}

impl RbDictionary {
    pub(crate) fn new(
        ruby: &Ruby,
        config_path: Option<String>,
        system_dict_path: Option<String>,
        user_dicts: Option<Vec<String>>,
    ) -> Result<Self, Error> {
        let user_dicts = user_dicts.unwrap_or_default();
        let load = |user_dicts: Vec<String>| -> Result<SudachiResult<JapaneseDictionary>, Error> {
            let cfg =
                build_dictionary_config(config_path.clone(), system_dict_path.clone(), user_dicts)?;
            Ok(JapaneseDictionary::from_cfg(&cfg))
        };
        let dict = load(user_dicts.clone())?.map_err(|error| {
            // The config is to blame only for a dictionary it named itself:
            // when the system dictionary is its own and the load succeeds
            // without the user dictionaries passed in, those are at fault.
            let dict_from_config = system_dict_path.is_none()
                && (user_dicts.is_empty() || !matches!(load(Vec::new()), Ok(Ok(_))));
            dictionary_load_error(&error, dict_from_config)
        })?;

        Ok(Self {
            pos_table: PosTable::build(ruby, &dict)?,
            inner: Arc::new(dict),
        })
    }

    /// The dictionary itself, for native code that outlives this call.
    pub(crate) fn shared(&self) -> Dict {
        self.inner.clone()
    }

    fn entry(&self, word_id: WordId) -> SudachiResult<RbMorpheme> {
        let entry = Entry::from_word_id(self.inner.clone(), word_id, InfoSubset::all())?;
        Ok(RbMorpheme::standalone(entry, self.pos_table))
    }

    /// Every dictionary entry that is a prefix of `text`, as one list over
    /// `text`. The query goes through the input-text plugins first, exactly as
    /// tokenization does (so ｶﾎﾞｽ and ＡＢＣ find their entries), and the
    /// input buffer maps each hit back onto the original text. One pass,
    /// linear in the length of the query.
    pub(crate) fn lookup(&self, text: RString) -> Result<RbMorphemeList, Error> {
        let dict = &self.inner;
        let mut input = InputBuffer::new();
        push_utf8(text, input.reset())?;
        input.start_build().map_err(lookup_error)?;
        for plugin in dict.input_text_plugins() {
            plugin.rewrite(&mut input).map_err(lookup_error)?;
        }
        input.build(dict.grammar()).map_err(lookup_error)?;

        let lexicon = dict.lexicon();
        let mut nodes = Vec::new();
        for hit in lexicon.lookup(input.current().as_bytes(), 0) {
            let info = lexicon.get_word_info(hit.word_id).map_err(lookup_error)?;
            // Both ends fit in 16 bits: the input is capped at 49149 bytes.
            let end_c = input.ch_idx(hit.end) as u16;
            let node = Node::new(0, end_c, 0, 0, 0, hit.word_id);
            nodes.push(ResultNode::new(node, 0, 0, hit.end as u16, info));
        }

        let list = MorphemeList::from_components(dict.clone(), input, nodes, InfoSubset::all());
        Ok(RbMorphemeList::new(list, self.pos_table, None))
    }

    /// Yields every public lexicon entry (system dictionary first, then each
    /// user dictionary) as a standalone morpheme.
    pub(crate) fn each_entry(ruby: &Ruby, rb_self: &Self) -> Result<Value, Error> {
        for word_id in rb_self.inner.lexicon().word_ids() {
            let entry = word_id
                .and_then(|word_id| rb_self.entry(word_id))
                .map_err(dictionary_error)?;
            let _: Value = ruby.yield_value(entry)?;
        }
        Ok(ruby.qnil().as_value())
    }

    /// Every entry whose normalized headword equals the normalized `surface`,
    /// found by scanning the whole lexicon, so entries that are not indexed for
    /// lookup are found too. The scan runs with the GVL released.
    pub(crate) fn lookup_all_entries(
        ruby: &Ruby,
        rb_self: &Self,
        surface: String,
    ) -> Result<RArray, Error> {
        let dict: &JapaneseDictionary = &rb_self.inner;
        let word_ids = without_gvl(|| -> SudachiResult<Vec<WordId>> {
            let found = dict.lookup_all_entries_subset(&surface, InfoSubset::HEADWORD)?;
            Ok(found.iter().map(|entry| entry.word_id()).collect())
        })
        .map_err(|stopped| {
            stopped.into_error(|message| {
                lookup_error(format_args!(
                    "panic while scanning the dictionary: {message}"
                ))
            })
        })?
        .map_err(lookup_error)?;

        let entries = ruby.ary_new_capa(word_ids.len());
        for word_id in word_ids {
            entries.push(rb_self.entry(word_id).map_err(lookup_error)?)?;
        }
        Ok(entries)
    }

    pub(crate) fn oov_morpheme(
        &self,
        pos_id: i64,
        surface: String,
        reading: Option<String>,
        normalized_form: Option<String>,
        dictionary_form: Option<String>,
    ) -> Result<RbMorpheme, Error> {
        let invalid_pos = || arg_error(format_args!("invalid part-of-speech id {pos_id}"));
        let entry = Entry::oov(
            self.inner.clone(),
            u16::try_from(pos_id).map_err(|_| invalid_pos())?,
            surface.clone(),
            reading.unwrap_or_else(|| surface.clone()),
            normalized_form.unwrap_or_else(|| surface.clone()),
            dictionary_form.unwrap_or(surface),
        )
        .map_err(|_| invalid_pos())?;
        Ok(RbMorpheme::standalone(entry, self.pos_table))
    }

    /// Every part of speech of this dictionary, indexed by POS id: the frozen
    /// table itself, not a copy.
    pub(crate) fn pos_list(ruby: &Ruby, rb_self: &Self) -> RArray {
        rb_self.pos_table.array(ruby)
    }

    /// The part of speech with this id, or nil when there is none.
    pub(crate) fn pos_of(
        ruby: &Ruby,
        rb_self: &Self,
        pos_id: Value,
    ) -> Result<Option<RArray>, Error> {
        // Not converted: 1.5 is not the id 1.
        let pos_id = Integer::from_value(pos_id)
            .ok_or_else(|| Error::new(ruby.exception_type_error(), "pos_id must be an Integer"))?;
        let table = rb_self.pos_table.array(ruby);
        // An id too large for any integer type is, like any other id out of
        // range, not one this dictionary has.
        match pos_id.to_usize() {
            Ok(index) if index < table.len() => table.entry(index as isize).map(Some),
            _ => Ok(None),
        }
    }

    /// The text after this dictionary's input-text plugins: what tokenization
    /// and lookup actually match against.
    pub(crate) fn normalize(&self, text: String) -> Result<String, Error> {
        TextNormalizer::from_shared_dictionary(self.inner.clone())
            .normalize(&text)
            .map_err(kabosu_error)
    }

    pub(crate) fn tokenizer(
        &self,
        mode: Option<Value>,
        fields: Option<Value>,
        debug: Option<bool>,
    ) -> Result<RbTokenizer, Error> {
        let subset = parse_subset(fields)?;
        let mode = parse_mode(mode)?;
        Ok(RbTokenizer::new(
            self.inner.clone(),
            self.pos_table,
            mode,
            subset,
            debug.unwrap_or(false),
        ))
    }
}
