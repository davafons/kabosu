# Benchmarks

Speed, memory and concurrency of kabosu, measured against the two things it
should be compared with:

- **SudachiPy 0.7.0**, the official Python binding to the same sudachi.rs core.
- **Raw sudachi.rs 0.7.0** (`bench/rust_bench`), the floor under both bindings.

All three load the same dictionary file with the same `sudachi.json`, read the
same corpus files, and must produce the same morpheme counts.

The last recorded run is [`results/round3.md`](results/round3.md), and
[`results/compare-main-round1-round3.md`](results/compare-main-round1-round3.md)
puts kabosu 0.7.0.1 (`main`) next to two stages of the binding rework that
followed it. Result JSON is written next to each report and is not committed.

## Running

```sh
bundle exec rake compile        # build the extension
bundle exec rake kabosu:install # a dictionary (core edition is used by default)
test/parity/setup.sh            # SudachiPy virtualenv; skipped when missing
bench/setup                     # download the corpus

bench/run                       # everything -> bench/results/latest.{md,json}
bench/run --label after-fix     # name the result files
bench/run --lib /path/to/kabosu/lib --label after-fix   # measure another checkout's build
bench/run --only speed,churn    # speed | memory | churn | threads
bench/run --quick               # one round, fewer passes: a smoke test, usable in CI
bench/run --render after-fix    # rebuild the .md from an existing .json
bench/run --compare main,round1,round2   # table of the kabosu rows of several runs
```

A full run takes about 35 minutes. With `--only`, the named suites are replaced
inside an existing result file of the same label and the rest is kept.
`--quick` checks that everything still runs; do not gate CI on its timings.

Every implementation/corpus combination is a separate process. Its result is
saved as soon as it finishes (`results/<label>.partial.json`), so `--resume`
continues an interrupted run. On Linux a process during which the machine was
suspended is discarded and run again, and the results list such repeats. Knobs, all optional:

| Variable | Default | Meaning |
|---|---|---|
| `KABOSU_LIB` | this checkout's `lib/` | `lib/` of the kabosu build to measure |
| `KABOSU_DICT` | newest installed `core` | dictionary file |
| `BENCH_PYTHON` | `test/parity/venv/bin/python` | Python with `sudachipy` |
| `BENCH_ROUNDS` | 3 | interleaved rounds for the timed suites |
| `BENCH_ITERS` / `BENCH_WARMUP` | 5 / 2 | passes per cell, per round |
| `BENCH_THREADS` / `BENCH_THREAD_REPS` | `1,2,4,8` / 3 | thread counts, runs per round |
| `BENCH_CHURN_TOKENIZERS` / `BENCH_CHURN_DICTS` | 5000 / 20 | churn iterations |
| `BENCH_SOAK_SENTENCES` | 1000000 | sentences tokenized before the steady-state RSS reading |

Each script also runs alone and prints its JSON, e.g. `ruby bench/bench_churn.rb`.

To compare two builds, run the suite once per build with a different `--label`
(rebuild in place, or point `KABOSU_LIB` at another checkout), then
`bench/run --compare`.

## What is measured

| Suite | Ruby | Python | Rust |
|---|---|---|---|
| speed | `bench_tokenize.rb` | `py/bench_tokenize.py` | `kabosu-bench speed` |
| memory | `bench_memory.rb` | `py/bench_memory.py` | `kabosu-bench memory` |
| churn | `bench_churn.rb` | `py/bench_churn.py` | `kabosu-bench churn` |
| threads | `bench_multithread.rb` | `py/bench_multithread.py` | `kabosu-bench threads` |

**Corpus.** *Wagahai wa Neko de Aru* (Natsume Soseki, Aozora Bunko, public
domain). `bench/run` derives two files from it once, and every implementation
reads those: `sentences.txt` (one sentence per line, split with
`Kabosu.split_sentences`) and `chunks.txt` (the same text cut into pieces of at
most 40 KB, because sudachi.rs rejects inputs over 49149 bytes, so the corpus
cannot be tokenized as one string).

**Speed.** One pass over a corpus, single thread, for every combination of
corpus (per sentence, large documents), split mode (A, B, C) and workload:

- *tokenize only*: call `tokenize`, drop the result.
- *+ surface*: also read `surface` of every morpheme.
- *+ 5 fields*: also read `surface`, `part_of_speech`, `reading_form`,
  `normalized_form`, `dictionary_form`.

Each corpus is measured in its own process, because what a process tokenized
before changes how fast it tokenizes next: a `StatefulTokenizer` that has seen
a 40 KB input clears a lattice of that size on every later call. This does not
make cells fully independent. Within a process the cells still run in a fixed
order (modes A, B, C; tokenize, surface, fields), and kabosu's field-reading
cells get slower as the process ages, with the extra time in malloc/free. Read
a late cell against the same cell of another build, not against an early one.
`BENCH_PRELUDE` in `bench/profile` reproduces the effect under a profiler.

kabosu-only APIs are measured as extra workloads on builds that have them and
skipped elsewhere: the bulk readers on `MorphemeList` (`surfaces`, and all
five fields), and `Tokenizer#tokenize_batch` called with `BENCH_BATCH` (64)
texts at a time, in both the speed and the thread suites.

Implementations run in interleaved rounds (rust, sudachipy, kabosu, repeat),
each round doing warm-up passes then measured passes. Samples from all rounds
are pooled; tables show the median with the min-max range, and ratios are given
both for medians and for best times. Throughput is given as morphemes, MB of
UTF-8 input and inputs per second.

The Rust runner drives a `StatefulTokenizer` and collects into a fresh
`MorphemeList` per input, which is what `ext/kabosu/src/tokenizer.rs` and
SudachiPy both do. It reads fields as borrowed `&str` and builds no
host-language objects, so it is a floor rather than a peer. `rust-stateless`
(the `StatelessTokenizer` API the old benchmark used) is reported as an extra
line; it is slower than the stateful path, which made the old Ruby/Rust ratio
look better than it was.

**Memory.** RSS read with `ps` at fixed points of one process: start, library
loaded, dictionary loaded, first tokenize, after 1 and 5 passes, after a soak
of a million sentences (the steady state), while holding every result, and
after dropping them. Peak RSS of the process comes from
`/usr/bin/time`. Ruby allocations per sentence are counted in a second process
with `GC.stat(:total_allocated_objects)` and the GC off (the same rule as
`test/allocation/measure.rb`), plus bytes and classes from `memory_profiler`
when that gem is installed. Python gets `tracemalloc` figures; CPython has no
counter of objects ever allocated, so that table is not a twin of the Ruby one.

**Churn.** Two scenarios that expose leaks, with RSS sampled after a full GC:

- tokenizer churn: `dict.create.tokenize(text)` 5000 times on one dictionary;
- dictionary churn: load a dictionary, tokenize, drop it, 20 times.

A healthy implementation stays flat.

**Threads.** N threads each make one pass over a corpus in mode C, with one
tokenizer shared by all threads or one per thread. Reported as total
throughput (best run, with the median next to it) and as speed-up over one
thread. Both corpora are run: kabosu releases the GVL once per `tokenize` call,
which on short sentences is every ~32 morphemes and on the large documents
every ~8000, so comparing the two shows what the per-call release and
re-acquire costs. A SudachiPy `Tokenizer` raises when
two threads use it at once, so its `shared` column only has a 1-thread figure.

## Caveats

- One machine, one run. The numbers describe that machine on that day; compare
  ratios and before/after deltas, not absolute times across machines.
- The load average at the start of the run is recorded in the results. On a
  busy machine the min-max range widens; prefer the "best" ratios then, and
  rerun if a range is wide.
- YJIT is measured as a separate `kabosu+yjit` column only when the Ruby that
  runs `bench/run` was built with it. The extension is compiled per Ruby, so
  comparing against another Ruby means rebuilding there.
- RSS includes the touched pages of the memory-mapped dictionary, which is why
  it keeps growing after the dictionary is "loaded". That part is common to
  all three implementations. Freed memory is often kept by the allocator, so
  "results dropped" rarely returns to the earlier level in any of them.
- The field-reading workloads read each field once. kabosu caches some field
  Strings on the morpheme and SudachiPy does not, so repeated reads would shift
  the comparison in kabosu's favour.
- Thread scaling on Apple silicon mixes performance and efficiency cores, and
  the 8-thread row can exceed the number of performance cores.

### Known upstream costs

Two costs seen in the profiles come from sudachi.rs 0.7.0 itself, not from
the binding. Neither has been reported upstream yet.

- **The lattice is cleared to the largest size it has ever had.** An analyzer
  that has once seen a 40 KB input clears a lattice that size on every later
  call (`Vec::clear` went from 2.8% to 12.9% of the time on short sentences).
  kabosu works around it by keeping separate analyzers for inputs over 4 KB.
- **Handing over a result empties the analyzer's buffers.**
  `MorphemeList::collect_results` swaps the analyzer's result vector and input
  buffer with the new list's empty ones (`StatefulTokenizer::swap_result`), so
  every call regrows them from nothing. On short sentences this is noise; on
  40 KB documents kabosu's tokenize is about 1.18x the raw Rust baseline, which
  keeps its buffers warm. SudachiPy builds its results the same way.

## Profiling

`bench/profile` runs one cell of the speed benchmark in a loop under a
profiler:

```sh
# A build with debug symbols, without touching the repo:
CARGO_PROFILE_RELEASE_DEBUG=true bundle exec rake compile

bench/profile                          # sentences:C:tokenize for 15 s
bench/profile sentences:C:surface 30   # corpus:mode:workload, seconds
bench/profile sentences:shared:tokenize:8 30   # corpus:scenario:workload:threads
BENCH_PRELUDE=chunks bench/profile sentences:C:surface   # after 3 passes over another corpus
KABOSU_LIB=/other/checkout/lib PROFILE_LABEL=fixed bench/profile
```

It needs [samply](https://github.com/mstange/samply) (`cargo install samply`),
and on Linux `kernel.perf_event_paranoid` at 1 or lower. Every thread is
sampled. Per cell it keeps the samply profile (`.json.gz`, open with `samply
load`), folds it into stacks with inlined frames expanded (`.folded`), renders
a flamegraph (`.svg`, when `inferno-flamegraph` is installed) and prints a
breakdown (`.txt`): self time by group, the hottest functions, an inclusive
tree, and per thread the split between Rust without the GVL, time under the
GVL, GVL hand-off and off-CPU time. To compare two builds, profile the same
cell for each and run `inferno-diff-folded a.folded b.folded |
inferno-flamegraph`.

Profiles go to `bench/profiles/` (ignored) or `PROFILE_DIR`.
