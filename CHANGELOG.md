# Changelog

Versions follow sudachi.rs: `0.7.0.x` wraps sudachi.rs `0.7.0`.

## 0.7.0.2 (2026-12-05)

A rework of the native binding. Tokenization output is unchanged (it is still
checked field by field against raw sudachi.rs and against SudachiPy), but a few
return types and edge-case behaviours are different: see **Changed**.

### Fixed

- **Tokenizers and dictionaries were never freed.** Each tokenizer left its
  analyzer, and through it the whole dictionary, in a thread-local cache that
  was never cleaned up: 5,000 short-lived tokenizers grew a process by 2.4 GB.
  Analyzers now live in a pool owned by the `Tokenizer` and go away with it.
- **`part_of_speech` could return another dictionary's part of speech.** The
  cache behind it was keyed by the dictionary's memory address, so a dictionary
  allocated where a collected one had lived inherited its entries. Each
  dictionary now owns one frozen table, indexed by POS id.
- **Errors were classified by pattern-matching their message**, which turned a
  missing dictionary under `~/.config/` into a `ConfigError` and
  `Ractor::UnsafeError` into a `DictionaryError`. The extension now raises the
  right `Kabosu::*Error` itself. Integers too large for native code
  (`pos_of(10**30)`) no longer raise `RangeError`.
- **An exception delivered during a call leaked what the call was using.**
  `Timeout`, `Thread#raise` and `Thread#kill` arriving while the GVL was
  released jumped out of the native code without running its cleanup. Calls
  now finish their cleanup first and re-raise afterwards.
- Input over the 49,149-byte limit is refused before it is copied; a failed
  call with a very large String used to leave a copy of it in the tokenizer.
- `Dictionary#lookup` took time quadratic in the length of the query (4 s for
  16,000 characters); it is a single pass now.
- `Morpheme#inspect` did not escape quotes.

### Known issues

- `Kabosu.split_sentences` with `with_checker: true` or `dictionary:` hardly
  splits at all. The checker of sudachi.rs 0.7.0 suppresses every boundary
  whose punctuation mark is a dictionary word (。 is one) unless it ends the
  text. Fixed upstream by sudachi.rs PR #369, not yet released; kabosu stays
  on 0.7.0, so leave the checker off. The tests for it are skipped until then.

### Changed

- `Tokenizer#mode` returns a Symbol (`:a`, `:b`, `:c`), the same value
  `tokenizer(mode:)` takes, instead of `"A"`/`"B"`/`"C"`. Modes are also
  accepted as Strings, in either case.
- `Tokenizer#fields` returns Symbols instead of Strings, one name per field,
  and every name it returns is accepted back by `fields:`. `synonym_group_ids`
  is reported under that name (it was `synonym_group_id`), and
  `dictionary_form_word_id` is no longer listed next to `dictionary_form`
  (both still select the same field).
- The Strings in `MorphemeList#surfaces` are frozen, like every other String
  kabosu returns for a morpheme.
- Every String a morpheme returns is frozen. `surface` and `dictionary_form`
  already were; `reading_form`, `normalized_form`, `user_data` and `to_s` now
  are too. Use `+m.reading_form` or `.dup` for a mutable copy.
- With a `fields:` subset, the word-info accessors (`a_unit_split`,
  `b_unit_split`, `c_unit_split`, `word_structure`, `synonym_group_ids`,
  `dictionary_form_word_id`) and `Morpheme#split` use only the fields that were
  loaded, as SudachiPy does; they used to read the full entry regardless. A
  tokenizer created without `fields:` is not affected.
- The parts returned by `Morpheme#split` report sudachi.rs's own `total_cost`
  for split nodes (`2147483647`, the same value a mode-A or mode-B tokenization
  reports) instead of a copy of the parent's cost.
- `Morpheme#split` defaults to `add_single: false`, as SudachiPy does: a
  morpheme with no finer split gives an empty list instead of a list holding
  itself. `mode:` is now required.
- `Kabosu.tokenize(text, tokenizer:)` is removed; it only called
  `tokenizer.tokenize(text)`.
- `Tokenizer#internal_cost` is gone: it was the cost of whichever thread's call
  finished last. Use `MorphemeList#internal_cost` on the result. That reader no
  longer has a writer, and is `nil` for lists that are not a tokenization.
- `MorphemeList#to_s` is the surfaces joined by spaces (as SudachiPy prints a
  list) instead of Ruby's default `#<Kabosu::MorphemeList…>`; `#each` returns
  the list.
- The native halves of the public methods (`Dictionary._new`, `#_create`,
  `Tokenizer#_tokenize`, `Morpheme#_split`, …) are private, and the internal
  `Kabosu::TokenBatch` class is gone.

### Added

- `Dictionary#tokenizer`, SudachiPy's name for `#create` (which stays).
- `Dictionary#pos_of(id)` and `Dictionary#pos_list`.
- `Dictionary#pos_matcher`: a `PosMatcher` bound to the dictionary, which
  decides each part of speech once and then matches morphemes by table lookup.
  `PosMatcher` gains `~`/`invert`, `bind`, `ids`, `size`, `each`/`to_a`, and
  works as a block (`select(&matcher)`) and in `case`/`grep`.
- `Tokenizer#tokenize_batch(texts)`: tokenizes an Array of texts with the GVL
  released once per 64 KB of text instead of once per text. With 8 threads on short sentences this scaled
  5.5x where one `tokenize` call per sentence scaled 3.0x (local measurement).
- `MorphemeList#readings`, `#dictionary_forms`, `#normalized_forms`,
  `#total_costs` and the new `#parts_of_speech` are read natively in one call,
  like `#surfaces`, without making Morpheme objects.
- `Kabosu.split_sentences(dictionary:)` accepts a `Kabosu::Dictionary`, which
  is reused, as well as a path, which is loaded on every call.
- `Morpheme#to_h` and `#deconstruct_keys` (pattern matching).
- `Morpheme#==`, `#eql?` and `#hash` compare by value: the same word of the
  same dictionary with the same surface and offsets, whichever object it was
  read through.
- A tokenizer keeps separate analyzers for inputs over 4 KB, so one large
  document no longer slows down every short sentence tokenized after it.
- `Kabosu.build_user_dict` releases the GVL while it builds.
- `Morpheme#length`/`#size` (in characters), `#raw_surface`, `#char_range` and
  `#byte_range`.
- `MorphemeList#length`, `#[start, length]`, `#[range]`, `#slice`.
- A precompiled `x64-mingw-ucrt` (Windows) gem is cross-built for release. It
  compiles and links; the test suite has not been run on Windows yet (CI has
  an experimental, non-blocking job for it).
- Paths may be Pathnames (anything with `#to_path`).
- `fields:` accepts a Set, Strings in either case, and SudachiPy's `pos`.
- `Dictionary#lookup_all_entries` releases the GVL during its scan.
- Native memory is reported to Ruby's GC and to `ObjectSpace.memsize_of`. An
  analyzer is reported by the longest input it has seen (about 11 MB after a
  45 KB document).
- Documented: thread safety, `fork`, the 49,149-byte input limit, and that
  Ractors are refused (`Ractor::UnsafeError`).
