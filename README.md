<p align="center">
  <img src="logo.png" alt="Kabosu" width="150">
</p>

<h1 align="center">Kabosu</h1>

<p align="center">
  <a href="https://rubygems.org/gems/kabosu"><img src="https://img.shields.io/gem/v/kabosu" alt="Gem Version"></a>
  <a href="https://github.com/davafons/kabosu/actions/workflows/edge.yml"><img src="https://github.com/davafons/kabosu/actions/workflows/edge.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/davafons/kabosu/blob/main/LICENSE"><img src="https://img.shields.io/github/license/davafons/kabosu" alt="License"></a>
  <a href="https://rubygems.org/gems/kabosu"><img src="https://img.shields.io/gem/dt/kabosu" alt="Downloads"></a>
</p>

Ruby bindings for [sudachi.rs](https://github.com/WorksApplications/sudachi.rs), a Rust implementation of the [Sudachi](https://github.com/WorksApplications/Sudachi) Japanese morphological analyzer.

## Usage

```ruby
require "kabosu"

# A dictionary, and a tokenizer made from it
dict = Kabosu::Dictionary.new(system_dict: Kabosu::Dictionary.path)
tokenizer = dict.tokenizer(mode: :c)

# Tokenize Japanese text
morphemes = tokenizer.tokenize("東京都に住んでいる")

# Bulk accessors for quick extraction
morphemes.surfaces          # => ["東京都", "に", "住ん", "で", "いる"]
morphemes.readings          # => ["トウキョウト", "ニ", "スン", "デ", "イル"]
morphemes.dictionary_forms  # => ["東京都", "に", "住む", "で", "いる"]
morphemes.to_s              # => "東京都 に 住ん で いる"

# Each morpheme exposes rich linguistic detail
morpheme = morphemes.first
morpheme.surface             # => "東京都"          - surface form (as it appears in text)
morpheme.part_of_speech      # => ["名詞", "固有名詞", "地名", "一般", "*", "*"]
                             #                     - four POS levels, conjugation type, conjugation form
morpheme.part_of_speech_id   # => 1349             - numeric POS id (see Dictionary#pos_of)
morpheme.dictionary_form     # => "東京都"          - base/dictionary form
morpheme.normalized_form     # => "東京都"          - normalized form
morpheme.reading_form        # => "トウキョウト"     - phonetic reading
morpheme.oov?                # => false            - out-of-vocabulary?
morpheme.dictionary_id       # => 0                - source dictionary id (-1 for OOV)
morpheme.word_id             # => 7159592          - internal word id
morpheme.synonym_group_ids   # => []               - synonym group ids
morpheme.dictionary_form_word_id # => -1           - dictionary-form word id (-1: the word itself)
morpheme.head_word_length    # => 9                - bytes of the normalized index form
morpheme.a_unit_split        # => [2290714, 3237156] - split-A word ids
morpheme.b_unit_split        # => []               - split-B word ids
morpheme.word_structure      # => [2290714, 3237156] - word-structure ids
morpheme.c_unit_split        # => []               - split-C word ids (V1 dictionaries)
morpheme.user_data           # => ""               - free text from a user dictionary's user_data column
morpheme.total_cost          # => 5221             - cumulative lattice path cost
morpheme.length              # => 3                - length in characters
morpheme.begin_c             # => 0                - start character offset
morpheme.end_c               # => 3                - end character offset
morpheme.char_range          # => 0...3            - text[m.char_range] == m.surface
morpheme.begin               # => 0                - start BYTE offset
morpheme.end                 # => 9                - end BYTE offset
morpheme.byte_range          # => 0...9            - text.byteslice(m.byte_range) == m.surface (UTF-8 text)
morpheme.system?             # => true             - from system dictionary?
morpheme.user?               # => false            - from user dictionary?

# Split text into natural Japanese sentence boundaries
Kabosu.split_sentences("東京都に住んでいる。大阪も好きだ。")
# => ["東京都に住んでいる。", "大阪も好きだ。"]
```

[CHANGELOG.md](CHANGELOG.md) lists what changed between releases, and [test/parity/PARITY.md](test/parity/PARITY.md) compares kabosu with SudachiPy, the official Python binding.

`begin`/`end` are byte offsets; use `begin_c`/`end_c`/`char_range` to index into a Ruby String. Every String a morpheme returns is frozen (`+m.surface` gives a mutable copy), and `part_of_speech` is a frozen Array shared by all morphemes with that part of speech.

## Installation

- Ruby >= 3.1
- No Rust is needed where a precompiled gem exists: Linux (`x86_64-linux`, `aarch64-linux`, and their `-musl` variants) and macOS (`arm64-darwin`, `x86_64-darwin`).
- Windows (`x64-mingw-ucrt`) is experimental: the precompiled gem is published only when its smoke test passes, and it has never been tested on a real Windows machine.
- Any other platform builds the extension from source on install, which needs a Rust toolchain and network access (sudachi.rs is fetched from GitHub).

Add to your Gemfile:

```ruby
gem "kabosu"
```

Then install and download a [Sudachi dictionary](https://github.com/WorksApplications/SudachiDict):

```sh
bundle install
bundle exec rake kabosu:install:small  # or :core, :full
```

Dictionary editions (from smallest to largest): `small`, `core`, `full`. See the [SudachiDict documentation](https://github.com/WorksApplications/SudachiDict?tab=readme-ov-file#dictionary-types) for details on the differences between editions.

kabosu 0.7 (sudachi.rs 0.7) reads only the V1 dictionary format: SudachiDict `20261015` or later.

## Upgrading from 0.6

sudachi.rs 0.7 changed the binary dictionary format, so a 0.6 setup needs three things:

1. **Reinstall the system dictionary.** Dictionaries installed by kabosu 0.6 are V0 and cannot be loaded. Run `rake kabosu:install` (or `install_if_missing`, which ignores V0 files), then drop the old ones with `rake kabosu:remove VERSION=...`. `rake kabosu:list` marks them.
2. **Rebuild user dictionaries** against that exact system dictionary: `rake kabosu:build_user_dict CSV=names.csv OUTPUT=names.dic` (or `Kabosu.build_user_dict`). A user dictionary now records which system dictionary it was built with, and loading it with a different one raises `Kabosu::DictionaryError`. The CSV uses the V1 column layout (see [Sudachi's user dictionary guide](https://github.com/WorksApplications/Sudachi/blob/develop/docs/user_dict.md)).
3. **Expect small tokenization differences.** sudachi.rs 0.7 aligned its lattice search, character-category handling and katakana OOV joining with Java Sudachi, so some inputs segment differently even with the same dictionary. Custom `char.def` files must replace `NOOOVBOW2` with `NOOOVBOW NOOOVEOW`.

Other visible changes: `Dictionary#lookup` normalizes the query first (`ｶﾎﾞｽ` finds カボス), joined numerals and katakana carry an OOV `word_id` instead of `4294967295`, and a custom config that names no `char.def`/`unk.def` falls back to the files built into sudachi.rs.

## Upgrading to 0.7.0.2

The fourth version number is kabosu's own; this release reworks the binding and changes some of its API. Tokenization output is the same. Details and the list of fixes are in [CHANGELOG.md](CHANGELOG.md).

| Before | Now |
|---|---|
| `Tokenizer#mode # => "C"` | `# => :c`, the value `tokenizer(mode:)` takes. Strings (`"C"`, `"c"`) are accepted as input. |
| `Tokenizer#fields # => ["surface", …]` | Symbols, one name per field; `synonym_group_id` is now `synonym_group_ids`, and `dictionary_form_word_id` is no longer listed. |
| `m.split(mode: :a)` returned `[m]` when there was nothing to split | Returns an empty list (SudachiPy's default). Pass `add_single: true` for the old behaviour. `mode:` is now required. |
| `Kabosu.tokenize(text, tokenizer: tok)` | Removed. Use `tok.tokenize(text)`. |
| `Tokenizer#internal_cost` | Removed (it was the last call from any thread). Use `tok.tokenize(text).internal_cost`. |
| `list.internal_cost = n` | Removed; it is read-only, and `nil` for lists that are not a tokenization. |
| `m.reading_form`, `normalized_form`, `user_data`, `to_s` returned mutable Strings | Frozen, like `surface` and `dictionary_form`. Use `+m.reading_form` for a mutable copy. |
| With `fields:`, `a_unit_split`, `word_structure`, `synonym_group_ids`, `split` … read the full entry anyway | They use only the fields that were loaded. No change without `fields:`. |
| Parts of `m.split` had the parent's `total_cost` | They have sudachi.rs's value for split nodes, `2147483647`. |
| `list.surfaces` returned mutable Strings | Frozen too. |
| `list.to_s # => "#<Kabosu::MorphemeList…>"` | The surfaces joined by spaces; `inspect` is unchanged. |
| `Dictionary._new`, `#_create`, `Tokenizer#_tokenize`, `Kabosu::TokenBatch` | Private or gone; they were never public API. |
| Errors re-raised from `RuntimeError` with a `cause` | Raised directly as the right `Kabosu::*Error`; a dictionary passed as `system_dict:` or `user_dicts:` that cannot be loaded is always `DictionaryError`, whatever its path looks like; one named by the config file is `ConfigError`. |

`Dictionary#create` still works; `#tokenizer` is the preferred name.

## Dictionary management

Rake tasks for managing Sudachi dictionaries:

```sh
rake kabosu:install:small       # Install a dictionary (VERSION=YYYYMMDD for a specific version)
rake kabosu:install_if_missing  # Same, but a no-op when a dictionary is already installed
rake kabosu:list                # List installed dictionaries
rake kabosu:versions            # Show available versions from GitHub
rake kabosu:path                # Show path to best available dictionary
rake kabosu:remove:small        # Remove a dictionary (VERSION=YYYYMMDD for a specific version)
```

Dictionaries are stored in `~/.kabosu/dict/` by default. Set `KABOSU_DICT_DIR` to customize — useful for pointing at a Docker volume so the dictionary persists across deployments.

In a Rails app, the rake tasks are auto-loaded via railtie — no manual `load` needed. For container entrypoints, `rake kabosu:install_if_missing` converges on the desired state without hitting the network on subsequent runs.

## Tokenization modes

Sudachi provides three [split modes](https://github.com/WorksApplications/Sudachi?tab=readme-ov-file#the-modes-of-splitting):

| Mode | Description |
|------|-------------|
| `A` | Short units (most granular) |
| `B` | Middle units |
| `C` | Named entity units (default) |

```ruby
dict = Kabosu::Dictionary.new(system_dict: Kabosu::Dictionary.path)
tok_a = dict.tokenizer(mode: :a)
tok_c = dict.tokenizer(mode: :c)
tok_a.tokenize("東京都").surfaces  # => ["東京", "都"]
tok_c.tokenize("東京都").surfaces  # => ["東京都"]
tok_a.mode                         # => :a

# A mode-C morpheme can be split further afterwards
tok_c.tokenize("東京都").first.split(mode: :a).surfaces  # => ["東京", "都"]
```

A mode is `:a`, `:b` or `:c` (also `Kabosu::MODE_A/B/C`, or a String in either case); `Tokenizer#mode` returns the Symbol.

`Morpheme#split` returns an empty list for a morpheme with no finer split, as SudachiPy does. Pass `add_single: true` to get the morpheme itself instead: `list.flat_map { _1.split(mode: :a, add_single: true).to_a }` is the mode-A tokenization.

## Input limits and errors

sudachi.rs indexes its input with 16-bit offsets, so one `tokenize` call takes at most **49,149 bytes** of UTF-8 (about 16,000 kana or kanji). Longer input raises `Kabosu::TokenizationError`; split it first, for example with `Kabosu.split_sentences`. The same limit applies to `Dictionary#lookup` and `#normalize`.

Text must be valid UTF-8 (or another encoding Ruby can transcode to it). Invalid bytes and binary Strings raise `EncodingError`. Text in another encoding is analyzed as its UTF-8 transcription, and byte offsets (`begin`, `end`, `byte_range`) count bytes of that transcription, not of the String you passed: slice `text.encode("UTF-8")` with them, or use the character offsets (`begin_c`, `end_c`, `char_range`), which are the same in any encoding.

| Error | Raised when |
|---|---|
| `Kabosu::ConfigError` | a config file is missing, unreadable or invalid, or names a dictionary that cannot be loaded |
| `Kabosu::DictionaryError` | a dictionary passed as `system_dict:` or `user_dicts:` cannot be loaded; a dictionary cannot be read or built |
| `Kabosu::TokenizationError` | `Tokenizer#tokenize` or `Morpheme#split` fails |
| `Kabosu::LookupError` | `Dictionary#lookup` or `#lookup_all_entries` fails |
| `Kabosu::SentenceSplitError` | `Kabosu.split_sentences` fails |
| `Kabosu::Error` | superclass of the above, and anything else native |

Bad arguments raise `ArgumentError`.

## Threads, processes and Ractors

- **Threads.** A `Dictionary` and a `Tokenizer` can be shared by any number of threads; create them once (for example at boot) and reuse them. `tokenize` releases the GVL while it analyzes, so threads tokenize in parallel, each on its own analyzer drawn from a small pool the tokenizer owns. `Dictionary#lookup_all_entries` and `Kabosu.split_sentences` release it too.
- **Many short texts from several threads.** Use `tokenizer.tokenize_batch(texts)`: it returns one `MorphemeList` per text but releases the GVL once per 64 KB of text instead of once per text. Handing the GVL back and forth after every sentence is what threads otherwise spend their time waiting for.
- **Timeouts and interrupts.** `Timeout`, `Thread#raise`, `Thread#kill` and signals are delivered when a call next takes the GVL back: after the text being analyzed (at most 49,149 bytes, a few milliseconds), or after the current 64 KB of a batch. The tokenizer stays usable and nothing is leaked. `Kabosu.build_user_dict` and `Dictionary#lookup_all_entries` run to the end first, which can take seconds.
- **Results.** A `MorphemeList` and its morphemes are ordinary Ruby objects: readable from any thread, and valid for as long as you hold them, even after the tokenizer and dictionary that made them are gone.
- **fork.** Objects created before a `fork` keep working in the child, and the dictionary's memory-mapped pages stay shared, so preloading in a forking server is cheap.
- **Ractors are not supported.** The extension is not marked Ractor-safe: calling it from a non-main Ractor raises `Ractor::UnsafeError`, and its objects can be neither shared with nor copied into a Ractor. Use threads.

Native memory is released when the Ruby object that owns it is garbage-collected, and is reported to the GC so that short-lived tokenizers and results do not pile up unseen.

## Advanced Use Cases

```ruby
# Custom system dictionary + optional user dictionaries
dict = Kabosu::Dictionary.new(
  system_dict: "/path/to/custom/system.dic",
  user_dicts: ["/path/to/domain.dic", "/path/to/names.dic"]
)

# Load only some word-info fields (faster); the others read as empty
tokenizer = dict.tokenizer(mode: :c, fields: %i[surface pos_id reading_form])
tokenizer.fields # => [:surface, :pos_id, :reading_form]

# Tokenize: a MorphemeList, which makes Morpheme objects only when asked
list = tokenizer.tokenize("国会議事堂前駅")
list.surfaces
list.first.part_of_speech
list.size
list[0]          # one Morpheme
list[0, 2]       # an Array of Morphemes, as are list[1..] and list.first(2)
list.internal_cost

# Whole-list readers: one native call each, no Morpheme objects made
list.surfaces; list.readings; list.dictionary_forms; list.normalized_forms
list.parts_of_speech; list.total_costs

# Pattern matching and Hashes
case list.first
in { part_of_speech: ["名詞", *], surface: } then surface
end
list.first.to_h

# Dictionary prefix lookup (the query is normalized first, like tokenization)
dict.lookup("東京都").surfaces   # => ["東", …, "東京", "東京都"]

# Morpheme split
m = tokenizer.tokenize("東京都").first
m.split(mode: :a).surfaces

# Sentence splitting
Kabosu.split_sentences("東京都に住んでいる。大阪も好きだ。", ranges: true)
Kabosu.split_sentences("長い文...", limit: 100)   # look at most 100 characters ahead for a boundary
```

`Kabosu.split_sentences` also takes `with_checker: true` or `dictionary: dict`, which consult a dictionary so that a boundary does not fall inside a word such as モーニング娘。. **In sudachi.rs 0.7.0 this is broken**: the checker also suppresses every boundary whose punctuation mark is itself a dictionary word, as 。 is, so most text comes back as one sentence. It is fixed upstream (sudachi.rs PR #369) but not released; leave the checker off until kabosu moves to that release.

Paths may be Strings or Pathnames. `Dictionary#create` is the older name of `#tokenizer` and still works.

The fields are `surface`, `pos_id`, `normalized_form`, `dictionary_form`, `reading_form`, `head_word_length`, `split_a`, `split_b`, `split_c`, `word_structure`, `synonym_group_ids` and `user_data`, as Symbols or Strings (SudachiPy's `pos` is accepted too). `Morpheme#split` needs `split_a`/`split_b`.

### Parts of speech

```ruby
# A matcher made by the dictionary decides every part of speech it has up
# front, so matching one of its morphemes is a table lookup.
nouns = dict.pos_matcher(["名詞"])
names = dict.pos_matcher(["名詞", "固有名詞"])       # trailing levels are wildcards
finite = dict.pos_matcher { |pos| pos[5] == "終止形-一般" }

list = tokenizer.tokenize("東京都に住んでいる")
list.select_pos(nouns).surfaces   # => ["東京都"]
list.reject_pos(nouns | finite).surfaces
nouns.match?(list.first)          # => true
list.select(&nouns)               # works as a block, and in `case`/`grep`

(nouns - names).size              # set operations: |, &, -, ~
(~nouns).to_a                     # the matching parts of speech
nouns.ids                         # and their ids

dict.pos_of(1349)   # => ["名詞", "固有名詞", "地名", "一般", "*", "*"]
dict.pos_list.size  # every part of speech, indexed by id

# Without a dictionary: compares strings, works on any object with #part_of_speech
Kabosu::PosMatcher.nouns
Kabosu::PosMatcher.new(["動詞"], ["形容詞"])
```

### Dictionary entries and forms (sudachi.rs 0.7)

```ruby
m = tokenizer.tokenize("住んでいた").first   # 住ん
m.dictionary_form_morpheme                   # the 住む entry itself: POS, reading, ids…
tokenizer.tokenize("附属").first.normalized_form_morpheme.surface # => "付属"
# A word that is its own form (and any OOV word of a tokenization) returns itself.

# Every entry in the loaded dictionaries, lazily (millions for `full`)
dict.entries.lazy.select(&:user?).first(10)

# Exact matches by scanning every entry, including ones not indexed for
# lookup. Slow on large dictionaries; prefer #lookup.
dict.lookup_all_entries("ｶﾎﾞｽ").surfaces     # => ["カボス"]

# Hand-made out-of-vocabulary morpheme; forms default to the surface
dict.oov_morpheme(m.part_of_speech_id, "ズィーガン", reading: "ジーガン")

# What tokenization actually sees after the input-text plugins
dict.normalize("ｶﾎﾞｽ ＡＢＣ コンピュータ〜〜") # => "カボス abc コンピューター"

# Compile a user dictionary against the installed system dictionary
Kabosu.build_user_dict("names.csv", output: "names.dic")
```

## Benchmarks

Kabosu is benchmarked against [SudachiPy](https://github.com/WorksApplications/sudachi.rs/tree/develop/python) (the official Python binding) and raw [sudachi.rs](https://github.com/WorksApplications/sudachi.rs), all three on the same dictionary file, config and corpus ([Wagahai wa Neko de Aru](https://www.aozora.gr.jp/cards/000148/card789.html), Aozora Bunko, public domain).

One pass over 6,428 sentences (207k morphemes), split mode C, single thread, median of 15 passes:

| Workload | sudachi.rs (Rust) | SudachiPy | kabosu | kabosu + YJIT |
|---|---:|---:|---:|---:|
| tokenize only | 263 ms | 264 ms | 290 ms | 286 ms |
| + `surface` of every morpheme | 264 ms | 306 ms | 348 ms | 328 ms |
| + 5 fields of every morpheme | 302 ms | 411 ms | 445 ms | 410 ms |

- Memory: 221 MB RSS at steady state with the core dictionary (SudachiPy 201 MB, Rust 184 MB); creating 5,000 tokenizers or reloading the dictionary 20 times leaves RSS flat.
- Threads: tokenize-only throughput on 8 threads is 4.4x one thread with a shared tokenizer, 5.0x with `tokenize_batch` (SudachiPy 6.7x with a tokenizer per thread).

Measured on an AMD Ryzen 7 5800X, Linux x86_64, Ruby 4.0.2, CPython 3.14.8 with SudachiPy 0.7.0, Rust 1.95.0, sudachi.rs 0.7.0, SudachiDict core 20261015. Rust reads fields as borrowed strings and builds no objects, so it is a floor rather than a peer. SudachiPy's Linux wheel is built with profile-guided optimization; kabosu is not.

Methodology, the full tables and how to reproduce are in [bench/README.md](bench/README.md).

## Contributing

```sh
bundle install

bundle exec rake kabosu:install # Install Sudachi dictionary

bundle exec rake compile        # Build the native extension  
bundle exec rake test           # Run tests

bench/run                       # Run benchmarks
```
