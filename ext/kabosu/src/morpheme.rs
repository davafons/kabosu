use magnus::typed_data::Obj;
use magnus::value::{Opaque, ReprValue};
use magnus::{
    gc, DataTypeFunctions, Error, IntoValue, RArray, RString, Ruby, TryConvert, TypedData, Value,
};
use std::cell::OnceCell;
use std::collections::hash_map::DefaultHasher;
use std::hash::{Hash, Hasher};
use std::mem::size_of;
use std::sync::Arc;
use sudachi::analysis::morpheme::{MorphemeRef, MorphemeView, SingleMorpheme};
use sudachi::dic::subset::InfoSubset;
use sudachi::dic::word_id::WordId;

use crate::dictionary::{Dict, PosTable};
use crate::errors::{catch_panic, dictionary_error, tokenization_error};
use crate::morpheme_list::RbMorphemeList;
use crate::parsing::parse_mode;

/// A morpheme that stands on its own rather than inside an analyzed text: a
/// dictionary entry or a hand-made OOV word. Its offsets cover its own surface.
pub(crate) type Entry = SingleMorpheme<Dict>;

enum Backing {
    /// The `index`-th morpheme of an analysis result. The list is a Ruby
    /// object, kept alive by `mark`.
    Listed {
        list: Opaque<Obj<RbMorphemeList>>,
        index: usize,
    },
    Standalone(Box<Entry>),
}

#[derive(TypedData)]
#[magnus(class = "Kabosu::Morpheme", mark, size, free_immediately)]
pub(crate) struct RbMorpheme {
    backing: Backing,
    pos_table: PosTable,
    // The two Strings callers ask for over and over, built on first ask and
    // handed out again after that. Measured on a real workload: 16.5 `surface`
    // and 6.0 `dictionary_form` calls per morpheme. The other accessors are
    // asked about once each and build a new String per call.
    surface: OnceCell<Opaque<RString>>,
    dictionary_form: OnceCell<Opaque<RString>>,
}

impl DataTypeFunctions for RbMorpheme {
    // The list, the cached Strings and the POS table are reachable only from
    // Rust, so the GC cannot see them without being told. The table is marked
    // here too so that it outlives the dictionary object it came from.
    fn mark(&self, marker: &gc::Marker) {
        if let Backing::Listed { list, .. } = &self.backing {
            marker.mark(*list);
        }
        self.pos_table.mark(marker);
        for cached in [&self.surface, &self.dictionary_form] {
            if let Some(string) = cached.get() {
                marker.mark(*string);
            }
        }
    }

    fn size(&self) -> usize {
        size_of::<Self>()
            + match self.backing {
                Backing::Listed { .. } => 0,
                Backing::Standalone(_) => size_of::<Entry>(),
            }
    }
}

type View<'a> = &'a dyn MorphemeView<Dictionary = Dict>;

// Every String a morpheme returns is frozen. Not only for safety: `+str`
// returns self for a mutable String and a mutable COPY for a frozen one, so a
// cached mutable String would let an innocent `buf = +m.surface; buf << other`
// write straight through into the cache and corrupt every later read. Frozen,
// that idiom keeps working and anything else fails loudly. The uncached
// accessors are frozen as well so that all of them behave alike.
fn frozen_string(ruby: &Ruby, text: &str) -> RString {
    let string = ruby.str_new(text);
    string.freeze();
    string
}

fn cached_string(
    ruby: &Ruby,
    cell: &OnceCell<Opaque<RString>>,
    text: impl FnOnce() -> RString,
) -> RString {
    ruby.get_inner(*cell.get_or_init(|| Opaque::from(text())))
}

fn word_ids_to_array(ruby: &Ruby, ids: &[WordId]) -> Result<RArray, Error> {
    let array = ruby.ary_new_capa(ids.len());
    for id in ids {
        array.push(id.as_raw())?;
    }
    Ok(array)
}

// The accessors take `&Ruby` as their first parameter instead of calling
// `Ruby::get()`: magnus hands the handle over for free, while `Ruby::get()`
// costs a thread-local access on every call.
impl RbMorpheme {
    pub(crate) fn listed(list: Obj<RbMorphemeList>, index: usize) -> Self {
        Self {
            backing: Backing::Listed {
                list: Opaque::from(list),
                index,
            },
            pos_table: list.pos_table(),
            surface: OnceCell::new(),
            dictionary_form: OnceCell::new(),
        }
    }

    pub(crate) fn standalone(entry: Entry, pos_table: PosTable) -> Self {
        Self {
            backing: Backing::Standalone(Box::new(entry)),
            pos_table,
            surface: OnceCell::new(),
            dictionary_form: OnceCell::new(),
        }
    }

    fn view<R>(&self, ruby: &Ruby, read: impl FnOnce(View<'_>) -> R) -> R {
        match &self.backing {
            Backing::Listed { list, index } => read(&ruby.get_inner(*list).analysis().get(*index)),
            Backing::Standalone(entry) => read(entry.as_ref()),
        }
    }

    pub(crate) fn surface(ruby: &Ruby, rb_self: &Self) -> RString {
        cached_string(ruby, &rb_self.surface, || {
            rb_self.view(ruby, |m| frozen_string(ruby, &m.surface()))
        })
    }

    pub(crate) fn dictionary_form(ruby: &Ruby, rb_self: &Self) -> RString {
        cached_string(ruby, &rb_self.dictionary_form, || {
            rb_self.view(ruby, |m| frozen_string(ruby, m.dictionary_form()))
        })
    }

    pub(crate) fn normalized_form(ruby: &Ruby, rb_self: &Self) -> RString {
        rb_self.view(ruby, |m| frozen_string(ruby, m.normalized_form()))
    }

    pub(crate) fn reading_form(ruby: &Ruby, rb_self: &Self) -> RString {
        rb_self.view(ruby, |m| frozen_string(ruby, m.reading_form()))
    }

    pub(crate) fn user_data(ruby: &Ruby, rb_self: &Self) -> RString {
        rb_self.view(ruby, |m| frozen_string(ruby, m.user_data()))
    }

    pub(crate) fn part_of_speech(ruby: &Ruby, rb_self: &Self) -> Result<RArray, Error> {
        let pos_id = rb_self.view(ruby, |m| m.part_of_speech_id());
        rb_self.pos_table.get(ruby, pos_id)
    }

    pub(crate) fn part_of_speech_id(ruby: &Ruby, rb_self: &Self) -> u16 {
        rb_self.view(ruby, |m| m.part_of_speech_id())
    }

    pub(crate) fn is_oov(ruby: &Ruby, rb_self: &Self) -> bool {
        rb_self.view(ruby, |m| m.is_oov())
    }

    pub(crate) fn is_system(ruby: &Ruby, rb_self: &Self) -> bool {
        rb_self.view(ruby, |m| m.word_id().is_system())
    }

    pub(crate) fn is_user(ruby: &Ruby, rb_self: &Self) -> bool {
        rb_self.view(ruby, |m| m.word_id().is_user())
    }

    pub(crate) fn dictionary_id(ruby: &Ruby, rb_self: &Self) -> i32 {
        rb_self.view(ruby, |m| m.dictionary_id())
    }

    pub(crate) fn word_id(ruby: &Ruby, rb_self: &Self) -> u32 {
        rb_self.view(ruby, |m| m.word_id().as_raw())
    }

    /// The word id of the dictionary form, or -1 for a word that is its own
    /// dictionary form (V1 dictionaries point such a word at itself), for OOV
    /// words, and when the tokenizer's `fields` left the dictionary form out.
    pub(crate) fn dictionary_form_word_id(ruby: &Ruby, rb_self: &Self) -> i64 {
        rb_self.view(ruby, |m| {
            let word_id = m.word_id();
            if word_id.is_oov() || !m.subset().contains(InfoSubset::DICTIONARY_FORM) {
                return -1;
            }
            match m.get_word_info().borrow_data().dictionary_form_word_id() {
                form if form == word_id || form == WordId::INVALID => -1,
                form => i64::from(form.as_raw()),
            }
        })
    }

    /// Bytes of the normalized index form (upstream's `index_form_length`).
    pub(crate) fn head_word_length(ruby: &Ruby, rb_self: &Self) -> usize {
        rb_self.view(ruby, |m| m.get_word_info().index_form_length())
    }

    pub(crate) fn begin(ruby: &Ruby, rb_self: &Self) -> usize {
        rb_self.view(ruby, |m| m.begin())
    }

    pub(crate) fn end(ruby: &Ruby, rb_self: &Self) -> usize {
        rb_self.view(ruby, |m| m.end())
    }

    pub(crate) fn begin_c(ruby: &Ruby, rb_self: &Self) -> usize {
        rb_self.view(ruby, |m| m.begin_c())
    }

    pub(crate) fn end_c(ruby: &Ruby, rb_self: &Self) -> usize {
        rb_self.view(ruby, |m| m.end_c())
    }

    /// Length in characters.
    pub(crate) fn length(ruby: &Ruby, rb_self: &Self) -> usize {
        rb_self.view(ruby, |m| m.end_c() - m.begin_c())
    }

    /// The cumulative lattice path cost up to this morpheme. Only meaningful
    /// for mode-C tokenization results: sudachi.rs gives the pieces of a split
    /// word `i32::MAX`, and standalone morphemes have no path at all.
    pub(crate) fn total_cost(ruby: &Ruby, rb_self: &Self) -> i32 {
        match &rb_self.backing {
            Backing::Listed { list, index } => {
                ruby.get_inner(*list).analysis().get(*index).total_cost()
            }
            Backing::Standalone(_) => 0,
        }
    }

    pub(crate) fn synonym_group_ids(ruby: &Ruby, rb_self: &Self) -> Result<RArray, Error> {
        rb_self.view(ruby, |m| {
            let ids = m.synonym_group_ids();
            let array = ruby.ary_new_capa(ids.len());
            for &id in ids {
                array.push(id)?;
            }
            Ok(array)
        })
    }

    pub(crate) fn a_unit_split(ruby: &Ruby, rb_self: &Self) -> Result<RArray, Error> {
        rb_self.view(ruby, |m| {
            word_ids_to_array(ruby, m.get_word_info().a_unit_split())
        })
    }

    pub(crate) fn b_unit_split(ruby: &Ruby, rb_self: &Self) -> Result<RArray, Error> {
        rb_self.view(ruby, |m| {
            word_ids_to_array(ruby, m.get_word_info().b_unit_split())
        })
    }

    pub(crate) fn c_unit_split(ruby: &Ruby, rb_self: &Self) -> Result<RArray, Error> {
        rb_self.view(ruby, |m| {
            word_ids_to_array(ruby, m.get_word_info().c_unit_split())
        })
    }

    pub(crate) fn word_structure(ruby: &Ruby, rb_self: &Self) -> Result<RArray, Error> {
        rb_self.view(ruby, |m| {
            word_ids_to_array(ruby, m.get_word_info().word_structure())
        })
    }

    pub(crate) fn dictionary_form_morpheme(
        ruby: &Ruby,
        rb_self: Obj<Self>,
    ) -> Result<Value, Error> {
        Self::form_morpheme(ruby, rb_self, |m| m.dictionary_form_morpheme())
    }

    pub(crate) fn normalized_form_morpheme(
        ruby: &Ruby,
        rb_self: Obj<Self>,
    ) -> Result<Value, Error> {
        Self::form_morpheme(ruby, rb_self, |m| m.normalized_form_morpheme())
    }

    // The dictionary entry this morpheme's dictionary/normalized form refers
    // to, as a standalone morpheme. A word of an analysis that is its own
    // form (and any OOV word of one) answers with itself, the same object. A
    // standalone morpheme always answers with a new object: the entry of the
    // form, or for a hand-made OOV morpheme a copy of itself.
    fn form_morpheme(
        ruby: &Ruby,
        rb_self: Obj<Self>,
        resolve: impl FnOnce(View<'_>) -> sudachi::error::SudachiResult<MorphemeRef<'_, Dict>>,
    ) -> Result<Value, Error> {
        rb_self.view(ruby, |m| match resolve(m).map_err(dictionary_error)? {
            MorphemeRef::Single(entry) => {
                let morpheme = Self::standalone(*entry, rb_self.pos_table);
                Ok(ruby.obj_wrap(morpheme).as_value())
            }
            _ => Ok(rb_self.as_value()),
        })
    }

    /// The sub-units of this morpheme in a finer split mode, as sudachi.rs
    /// computes them. Answers with a native list for a morpheme of an analysis
    /// and with an Array for a standalone one; the Ruby side wraps either.
    ///
    /// With `add_single`, a morpheme that has no finer split answers with
    /// itself instead of nothing.
    pub(crate) fn split(
        ruby: &Ruby,
        rb_self: &Self,
        mode: Option<Value>,
        add_single: bool,
    ) -> Result<Value, Error> {
        let mode = parse_mode(mode)?;

        match &rb_self.backing {
            Backing::Listed { list, index } => {
                let source = ruby.get_inner(*list);
                let analysis = source.analysis();
                let mut parts = analysis.empty_clone();
                // sudachi.rs unwraps while reading the sub-unit entries.
                let was_split = catch_panic("splitting a morpheme", || {
                    analysis.split_into(mode, *index, &mut parts)
                })
                .map_err(tokenization_error)?
                .map_err(tokenization_error)?;
                if !was_split && add_single {
                    analysis.copy_slice(*index, *index + 1, &mut parts);
                }
                let parts = RbMorphemeList::sharing_input(parts, rb_self.pos_table);
                Ok(ruby.obj_wrap(parts).as_value())
            }
            Backing::Standalone(entry) => {
                let parts = entry.split(mode).map_err(tokenization_error)?;
                let was_split = !matches!(&parts[..], [only] if only.word_id() == entry.word_id());
                let array = ruby.ary_new_capa(parts.len());
                if was_split || add_single {
                    for part in parts {
                        array.push(Self::standalone(part, rb_self.pos_table))?;
                    }
                }
                Ok(array.into_value_with(ruby))
            }
        }
    }

    /// Two morphemes are equal when they are the same word of the same
    /// dictionary with the same surface and offsets, whichever list or object
    /// they were read through.
    pub(crate) fn is_equal(ruby: &Ruby, rb_self: &Self, other: Value) -> bool {
        let Ok(other) = <&Self>::try_convert(other) else {
            return false;
        };
        if std::ptr::eq(rb_self, other) {
            return true;
        }
        rb_self.view(ruby, |a| {
            other.view(ruby, |b| {
                a.word_id() == b.word_id()
                    && a.begin() == b.begin()
                    && a.end() == b.end()
                    && Arc::ptr_eq(a.dict(), b.dict())
                    && *a.surface() == *b.surface()
            })
        })
    }

    pub(crate) fn hash(ruby: &Ruby, rb_self: &Self) -> u64 {
        let mut hasher = DefaultHasher::new();
        rb_self.view(ruby, |m| {
            (m.word_id().as_raw(), m.begin(), m.end()).hash(&mut hasher);
            m.surface().hash(&mut hasher);
        });
        // Ruby wants a Fixnum.
        hasher.finish() >> 2
    }

    pub(crate) fn inspect(ruby: &Ruby, rb_self: &Self) -> String {
        rb_self.view(ruby, |m| {
            format!(
                "#<Kabosu::Morpheme surface={:?} pos_id={} reading={:?} {}..{}>",
                &*m.surface(),
                m.part_of_speech_id(),
                m.reading_form(),
                m.begin_c(),
                m.end_c(),
            )
        })
    }
}
