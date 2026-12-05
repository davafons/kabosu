"""Memory: the SudachiPy twin of bench/bench_memory.rb. Run through bench/run.

With the argument `allocations` it runs the tracemalloc part instead.
"""

import gc
import os
import sys
import tracemalloc

import support

def read5(m):
    m.surface()
    m.part_of_speech()
    m.reading_form()
    m.normalized_form()
    m.dictionary_form()


def fields5(tok, texts):
    for s in texts:
        for m in tok.tokenize(s):
            read5(m)


def main():
    phases = []

    def mark(name):
        phases.append({"name": name, "rss_mb": support.rss_mb()})

    # `import support` has already pulled sudachipy in, so "start" is not a bare
    # interpreter here; bench/run measures the bare interpreters separately.
    mark("start")
    sentences = support.sentences()
    mark("runtime_loaded")
    dictionary = support.load_dictionary()
    mark("dict_loaded")
    tok = dictionary.tokenizer(mode=support.MODES["C"])
    for m in tok.tokenize(sentences[0]):
        read5(m)
    mark("first_tokenize")
    if sys.argv[1:] == ["allocations"]:
        return allocations(tok, sentences)

    fields5(tok, sentences)
    mark("after_1_pass")
    for _ in range(4):
        fields5(tok, sentences)
    gc.collect()
    mark("after_5_passes")
    soak = int(os.environ.get("BENCH_SOAK_SENTENCES", "1000000"))
    for _ in range(5, -(-soak // len(sentences))):
        fields5(tok, sentences)
    gc.collect()
    mark("after_soak")

    gc.collect()
    before_rss = support.rss_mb()
    before_blocks = sys.getallocatedblocks()
    held = [tok.tokenize(s) for s in sentences]
    gc.collect()
    lists_only = {
        "rss_delta_mb": support.rss_mb() - before_rss,
        "live_objects": sys.getallocatedblocks() - before_blocks,
    }
    mark("holding_lists")
    held_morphemes = []
    for lst in held:
        for m in lst:
            read5(m)
            held_morphemes.append(m)
    morphemes = len(held_morphemes)
    gc.collect()
    with_fields = {
        "rss_delta_mb": support.rss_mb() - before_rss,
        "live_objects": sys.getallocatedblocks() - before_blocks,
    }
    mark("holding_results")
    del held, held_morphemes, lst, m
    gc.collect()
    mark("results_dropped")
    support.emit(
        {
            "impl": "sudachipy",
            "versions": support.versions(),
            "phases": phases,
            "held": {"morphemes": morphemes, "lists_only": lists_only, "with_fields": with_fields},
        }
    )


def allocations(tok, sentences):
    # Python has no counter of objects ever allocated, so the nearest thing to
    # Ruby's objects-per-sentence is tracemalloc: the peak of traced bytes while a
    # pass runs and discards its results. It sees the Python allocator only, not
    # the Rust heap behind a MorphemeList.
    sample = sentences[:2000]
    sample_morphemes = sum(len(tok.tokenize(s)) for s in sample)
    workloads = {}

    def w_tokenize(texts):
        for s in texts:
            tok.tokenize(s)

    def w_surface(texts):
        for s in texts:
            for m in tok.tokenize(s):
                m.surface()

    for name, body in [("tokenize", w_tokenize), ("surface", w_surface), ("fields5", lambda t: fields5(tok, t))]:
        body(sample)
        gc.collect()
        tracemalloc.start()
        base, _ = tracemalloc.get_traced_memory()
        tracemalloc.reset_peak()
        body(sample)
        current, peak = tracemalloc.get_traced_memory()
        tracemalloc.stop()
        workloads[name] = {"traced_peak_bytes": peak - base, "traced_retained_bytes": current - base}

    support.emit(
        {
            "impl": "sudachipy",
            "allocations": {"sentences": len(sample), "morphemes": sample_morphemes, "workloads": workloads},
        }
    )


if __name__ == "__main__":
    main()
