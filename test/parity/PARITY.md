# kabosu ↔ SudachiPy parity

How close are kabosu's Ruby bindings to the official [SudachiPy](https://github.com/WorksApplications/SudachiPy)
Python bindings? Both wrap the same `sudachi.rs` core (kabosu via magnus, SudachiPy
via PyO3), so this measures the binding layer, not the analyzer.

Two suites prove the claim mechanically. Both run kabosu and SudachiPy **against
the same dictionary, config, and resources** and assert identical values:

| Suite | Inputs | Covers |
|---|---|---|
| `test/parity_test.rb` | `test/conformance/corpus.txt`, modes A/B/C | every morpheme field both bindings expose |
| `test/parity_features_test.rb` | `test/parity/cases.json` | edge-case inputs, `split`, `lookup`, `lookup_all_entries`, `normalize`, `oov_morpheme`, `fields:` subsets, form morphemes, POS matchers, `pos_of`, `entries`, a user dictionary |

As of sudachi.rs / SudachiPy **v0.7.0**, dictionary `20261015` (core): **all
assertions of both suites pass (3759 + 375) — zero value divergences.** The edge
cases include the empty string, whitespace-only and multi-line text, half-width
kana, emoji and other non-BMP characters, combining marks, and text at and one
byte over the 49,149-byte input limit (which both bindings reject).

The bindings are therefore *output-identical*. What differs is API surface and
ergonomics.

## Morpheme: field-by-field

| Concept | SudachiPy | kabosu | Values agree? |
|---|---|---|---|
| Surface | `surface()` | `surface` | ✅ verified |
| Surface before projection | `raw_surface()` | `raw_surface` (same as `surface`: kabosu has no projections) | ✅ |
| Part of speech (6-tuple) | `part_of_speech()` | `part_of_speech` | ✅ verified |
| POS id | `part_of_speech_id()` | `part_of_speech_id` | ✅ verified |
| Dictionary (base) form | `dictionary_form()` | `dictionary_form` | ✅ verified |
| Normalized form | `normalized_form()` | `normalized_form` | ✅ verified |
| Reading form | `reading_form()` | `reading_form` | ✅ verified |
| Out-of-vocabulary | `is_oov()` | `oov?` | ✅ verified |
| Dictionary id | `dictionary_id()` | `dictionary_id` | ✅ verified |
| Word id | `word_id()` | `word_id` | ✅ verified |
| Synonym group ids | `synonym_group_ids()` | `synonym_group_ids` | ✅ verified |
| User data | `user_data()` | `user_data` | ✅ verified |
| Length in characters | `len(m)` | `length` / `size` | ✅ verified |
| **Start offset (chars)** | `begin()` | `begin_c` | ✅ verified (renamed) |
| **End offset (chars)** | `end()` | `end_c` | ✅ verified (renamed) |
| Split into sub-units | `split(mode, add_single=False)` | `split(mode:, add_single: false)` | ✅ verified |
| Form morphemes | `dictionary_form_morpheme()`, `normalized_form_morpheme()` | same names | ✅ verified |
| Head word length | — (removed in 0.7) | `head_word_length` | conformance suite only |
| Dictionary-form word id | — (removed in 0.7) | `dictionary_form_word_id` | conformance suite only |
| A-unit split ids | — (removed in 0.7) | `a_unit_split` | conformance suite only |
| B-unit split ids | — (removed in 0.7) | `b_unit_split` | conformance suite only |
| Word structure ids | — (removed in 0.7) | `word_structure` | conformance suite only |

### Differences

**Offset semantics (the one gotcha).** SudachiPy's `begin()`/`end()` are
**character** offsets. kabosu names those `begin_c`/`end_c` and *additionally*
exposes **byte** offsets as `begin`/`end`. Code ported from SudachiPy that calls
`begin()`/`end()` must use `begin_c`/`end_c` in kabosu, not `begin`/`end`.
`char_range` (`text[m.char_range] == m.surface`) and `byte_range` make either
kind hard to get wrong.

Byte offsets are offsets into the UTF-8 text that was analyzed. For a String
in another encoding that is its transcription, so `byteslice` the transcoded
text, or use the character offsets.

**Equality is by value.** SudachiPy morphemes compare by identity: two reads
of `morphemes[0]` are different, unequal objects. In kabosu `==`, `eql?` and
`hash` compare the word: the same entry of the same dictionary with the same
surface and offsets. So `list[0] == list.to_a[0]`, a morpheme works as a Hash
key, and morphemes of two different texts are equal when the same word sits
at the same offsets with the same surface in both. Use `equal?` for identity.

**`split` takes keywords.** `m.split(mode: :a)` and
`m.split(mode: :a, add_single: true)`, with SudachiPy's default
(`add_single: false`: a morpheme with no finer split gives an empty list).
One caveat for anyone comparing the two: in SudachiPy 0.7.0
`m.split(mode, add_single=True)` panics (`PanicException: index out of bounds`)
for an unsplittable morpheme of a tokenized list, because the copied node is
left pointing at an empty input buffer. kabosu shares the input buffer with the
source list and returns the morpheme. The parity suite therefore compares the
default, and checks `add_single: true` by its definition.

**WordInfo is flattened.** SudachiPy 0.7 removed `get_word_info()`, so it no
longer exposes these fields at all. kabosu keeps them on the morpheme
(`head_word_length`, `a_unit_split`, …); they are checked against raw sudachi.rs
by `test/conformance_test.rb` instead of against SudachiPy.

**kabosu-only accessors:** `begin`/`end` (byte offsets), `byte_range`,
`char_range`, `total_cost`, `system?`, `user?`.

## Dictionary / Tokenizer level

| Concept | SudachiPy | kabosu |
|---|---|---|
| Build a dictionary | `Dictionary(config_path=, resource_dir=, dict=)` | `Kabosu::Dictionary.new(config:, system_dict:, user_dicts:)` |
| Create a tokenizer | `dict.tokenizer(mode=SplitMode.C, fields=None)` | `dict.tokenizer(mode: :c, fields: nil)` (alias `create`) |
| Tokenize | `tokenizer.tokenize(text)` | `tokenizer.tokenize(text)` |
| Split mode | `SplitMode.A/B/C`, or `"A"`/`"a"`… | `:a`/`:b`/`:c` (`Kabosu::MODE_A/B/C`), or `"A"`/`"a"`… |
| Tokenizer's mode | `tokenizer.mode` | `tokenizer.mode` (a Symbol) |
| Field subsets | `fields={"surface", "pos", …}` | `fields: %i[surface pos_id …]` (SudachiPy's names accepted) |
| POS by id | `dict.pos_of(pos_id)` | `dict.pos_of(pos_id)`; all of them: `dict.pos_list` |
| POS matcher | `dict.pos_matcher([...])`, `dict.pos_matcher(fn)` | `dict.pos_matcher([...], ...)`, `dict.pos_matcher { }`; also dictionary-free `Kabosu::PosMatcher.new` |
| Matcher algebra | `\|`, `&`, `-`, `~`, `len`, iteration | `\|`, `&`, `-`, `~`, `size`, `each`/`to_a`, `ids` |
| Lookup | `dict.lookup(text)` — exact matches | `dict.lookup(text)` — every prefix match |
| Scan all entries | `dict.entries()`, `dict.lookup_all_entries(s)` | `dict.entries`, `dict.lookup_all_entries(s)` |
| OOV morpheme | `dict.oov_morpheme(pos_id, surface, ...)` | `dict.oov_morpheme(pos_id, surface, reading:, ...)` |
| Normalize text | `dict.text_normalizer().normalize(s)` | `dict.normalize(s)` |
| Path cost of a result | `morphemes.get_internal_cost()` | `morphemes.internal_cost` |
| List as text | `str(morphemes)` — surfaces joined by spaces | `morphemes.to_s` |
| Build a user dictionary | `sudachipy ubuild` (CLI) | `Kabosu.build_user_dict`, `rake kabosu:build_user_dict` |
| Errors | `sudachipy.errors.SudachiError` | `Kabosu::Error` and its subclasses, by what failed |

**kabosu adds**, with no SudachiPy equivalent: a `MorphemeList` with bulk
accessors (`surfaces`, `readings`, `dictionary_forms`, `normalized_forms`,
`total_costs`, `parts_of_speech`), `tokenize_batch`, POS filtering (`select_pos`/`reject_pos`), jpdb-style
`group_morphemes`, sentence splitting (`Kabosu.split_sentences`), and built-in
dictionary management (`Kabosu::Dictionary.install/list/path`).

**Known upstream bug.** `Kabosu.split_sentences` with a dictionary checker
(`with_checker: true` or `dictionary:`) suppresses nearly every boundary in
sudachi.rs 0.7.0: a one-character dictionary word ending on the boundary (。)
blocks it whenever text follows. Fixed by sudachi.rs PR #369, unreleased. The
two tests of the intended behaviour in `test/tokenizer_test.rb` are skipped
until kabosu moves to a release that has it.

**SudachiPy adds**, with no kabosu equivalent: surface projections
(`projection=`), the HuggingFace `pre_tokenizer`, and `out=` parameters for
reusing a `MorphemeList`.

### Differences

**`lookup` returns prefixes.** SudachiPy's `lookup` returns only the entries
that match the whole query, and reports them against the *normalized* query.
kabosu returns every entry that is a prefix of the query, with surfaces and
offsets on the *original* text. The full-length hits are SudachiPy's result;
the parity suite compares exactly those.

**The split mode is fixed per tokenizer.** SudachiPy still accepts
`tokenize(text, mode)`, but documents it as deprecated in favour of one
tokenizer per mode plus `Morpheme.split`, which is what kabosu offers.

**A kabosu tokenizer can be shared between threads.** SudachiPy raises
`SudachiError` when one `Tokenizer` is used from two threads at once, and asks
for one tokenizer per thread. A kabosu `Tokenizer` keeps a pool of analyzers,
so any number of threads may call `tokenize` on it at the same time; both
bindings release their interpreter lock while analyzing.

**Field names.** kabosu's `fields:` takes Symbols or Strings, in either case,
and reports the loaded fields back from `tokenizer.fields`. It accepts
SudachiPy's names (`pos`, `synonym_group_ids`, …) and also lets you select
`head_word_length` and `split_c`, which SudachiPy cannot name.

## Reproducing

```sh
test/parity/setup.sh                  # create venv, pip install sudachipy==0.7.0
ruby -Ilib test/parity/generate.rb    # regenerate fixtures from SudachiPy
bundle exec ruby -Ilib -Itest test/parity_test.rb
bundle exec ruby -Ilib -Itest test/parity_features_test.rb
```

`generate.rb` runs `dump_sudachipy.py` (corpus tokenization) and
`dump_features.py` (everything in `cases.json`), and builds the user dictionary
both bindings then load from `user_dict.csv`. `records.rb` is the Ruby half of
`dump_features.py`: the two must build the same records.
