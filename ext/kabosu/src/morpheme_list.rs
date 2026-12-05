use magnus::typed_data::Obj;
use magnus::value::ReprValue;
use magnus::{gc, DataTypeFunctions, Error, RArray, Ruby, TypedData};
use std::mem::size_of;
use sudachi::analysis::mlist::MorphemeList;
use sudachi::analysis::node::ResultNode;

use crate::dictionary::{Dict, PosTable};
use crate::grouping::group_ranges;
use crate::morpheme::RbMorpheme;
use crate::nogvl::report_native_memory;

/// sudachi.rs's own result type: the analyzed text plus one node per morpheme.
pub(crate) type Analysis = MorphemeList<Dict>;

/// One analysis result (a tokenized text, a lookup, a split), kept exactly as
/// sudachi.rs produced it. Morphemes are `(list, index)` handles into it, so
/// nothing is copied per morpheme and a field costs nothing until it is asked
/// for. SudachiPy has the same shape.
#[derive(TypedData)]
#[magnus(class = "Kabosu::NativeMorphemeList", mark, size, free_immediately)]
pub(crate) struct RbMorphemeList {
    list: Analysis,
    pos_table: PosTable,
    /// The lattice path cost, for lists that are a tokenization result.
    path_cost: Option<i32>,
    /// False for a list split from another one: the input buffer belongs to,
    /// and is counted by, the list it was split from.
    owns_input: bool,
    reported_bytes: isize,
}

// SAFETY: `MorphemeList` shares its input buffer through an `Rc`, which is not
// thread-safe on its own. Every access to this struct, including its drop
// during GC sweeping, happens while holding the GVL, so the `Rc` is never
// touched by two threads at once. It must never be handed to code that runs
// with the GVL released.
unsafe impl Send for RbMorphemeList {}

impl DataTypeFunctions for RbMorphemeList {
    fn mark(&self, marker: &gc::Marker) {
        self.pos_table.mark(marker);
    }

    fn size(&self) -> usize {
        size_of::<Self>() + self.native_bytes()
    }
}

impl Drop for RbMorphemeList {
    fn drop(&mut self) {
        report_native_memory(-self.reported_bytes);
    }
}

#[derive(Clone, Copy)]
enum Form {
    Reading,
    Dictionary,
    Normalized,
}

/// Bytes an `InputBuffer` holds per byte of text: the original and normalized
/// copies plus their byte and character index tables.
const INPUT_BYTES_PER_TEXT_BYTE: usize = 40;

impl RbMorphemeList {
    /// Wraps an analysis that owns its input (a tokenization or a lookup).
    pub(crate) fn new(list: Analysis, pos_table: PosTable, path_cost: Option<i32>) -> Self {
        Self::reported(list, pos_table, path_cost, true)
    }

    /// Wraps a list that shares its input with the list it was split from.
    pub(crate) fn sharing_input(list: Analysis, pos_table: PosTable) -> Self {
        Self::reported(list, pos_table, None, false)
    }

    fn reported(
        list: Analysis,
        pos_table: PosTable,
        path_cost: Option<i32>,
        owns_input: bool,
    ) -> Self {
        let mut this = Self {
            list,
            pos_table,
            path_cost,
            owns_input,
            reported_bytes: 0,
        };
        this.reported_bytes = this.native_bytes() as isize;
        report_native_memory(this.reported_bytes);
        this
    }

    fn native_bytes(&self) -> usize {
        let nodes = self.list.len() * size_of::<ResultNode>();
        if self.owns_input {
            nodes + self.list.surface().len() * INPUT_BYTES_PER_TEXT_BYTE
        } else {
            nodes
        }
    }

    pub(crate) fn analysis(&self) -> &Analysis {
        &self.list
    }

    pub(crate) fn pos_table(&self) -> PosTable {
        self.pos_table
    }

    pub(crate) fn size(&self) -> usize {
        self.list.len()
    }

    pub(crate) fn internal_cost(&self) -> Option<i32> {
        self.path_cost
    }

    pub(crate) fn morpheme_at(rb_self: Obj<Self>, index: usize) -> Option<RbMorpheme> {
        (index < rb_self.list.len()).then(|| RbMorpheme::listed(rb_self, index))
    }

    /// Every morpheme at once: one call instead of one per index when a list
    /// is iterated.
    pub(crate) fn morphemes(ruby: &Ruby, rb_self: Obj<Self>) -> Result<RArray, Error> {
        let morphemes = ruby.ary_new_capa(rb_self.list.len());
        for index in 0..rb_self.list.len() {
            morphemes.push(RbMorpheme::listed(rb_self, index))?;
        }
        Ok(morphemes)
    }

    // The bulk readers: one value per morpheme, straight from the analysis,
    // without making a Morpheme object for any of them. Strings are frozen,
    // like the ones a Morpheme returns.

    fn forms(&self, ruby: &Ruby, form: Form) -> Result<RArray, Error> {
        let forms = ruby.ary_new_capa(self.list.len());
        for morpheme in self.list.iter() {
            let string = ruby.str_new(match form {
                Form::Reading => morpheme.reading_form(),
                Form::Dictionary => morpheme.dictionary_form(),
                Form::Normalized => morpheme.normalized_form(),
            });
            string.freeze();
            forms.push(string)?;
        }
        Ok(forms)
    }

    pub(crate) fn surfaces(ruby: &Ruby, rb_self: &Self) -> Result<RArray, Error> {
        let surfaces = ruby.ary_new_capa(rb_self.list.len());
        for morpheme in rb_self.list.iter() {
            let surface = ruby.str_new(&morpheme.surface());
            surface.freeze();
            surfaces.push(surface)?;
        }
        Ok(surfaces)
    }

    pub(crate) fn reading_forms(ruby: &Ruby, rb_self: &Self) -> Result<RArray, Error> {
        rb_self.forms(ruby, Form::Reading)
    }

    pub(crate) fn dictionary_forms(ruby: &Ruby, rb_self: &Self) -> Result<RArray, Error> {
        rb_self.forms(ruby, Form::Dictionary)
    }

    pub(crate) fn normalized_forms(ruby: &Ruby, rb_self: &Self) -> Result<RArray, Error> {
        rb_self.forms(ruby, Form::Normalized)
    }

    pub(crate) fn parts_of_speech(ruby: &Ruby, rb_self: &Self) -> Result<RArray, Error> {
        let parts = ruby.ary_new_capa(rb_self.list.len());
        for morpheme in rb_self.list.iter() {
            parts.push(rb_self.pos_table.get(ruby, morpheme.part_of_speech_id())?)?;
        }
        Ok(parts)
    }

    pub(crate) fn total_costs(ruby: &Ruby, rb_self: &Self) -> Result<RArray, Error> {
        let costs = ruby.ary_new_capa(rb_self.list.len());
        for morpheme in rb_self.list.iter() {
            costs.push(morpheme.total_cost())?;
        }
        Ok(costs)
    }

    /// jpdb-style grouping: an Array of Arrays of `Kabosu::Morpheme`.
    pub(crate) fn group_morphemes(ruby: &Ruby, rb_self: Obj<Self>) -> Result<RArray, Error> {
        let ranges = group_ranges(&rb_self.list);
        let groups = ruby.ary_new_capa(ranges.len());
        for range in ranges {
            let group = ruby.ary_new_capa(range.len());
            for index in range {
                group.push(RbMorpheme::listed(rb_self, index))?;
            }
            groups.push(group)?;
        }
        Ok(groups)
    }
}
