"""Concurrency: the SudachiPy twin of bench/bench_multithread.rb.

SudachiPy releases the GIL during analysis too, but a Tokenizer cannot be used
by two threads at once (it raises), so the "shared" scenario is recorded as an
error when that happens and only "per_thread" yields numbers past one thread.
"""

import os
import threading

import support


def w_tokenize(tok, texts):
    for s in texts:
        tok.tokenize(s)


def w_fields5(tok, texts):
    for s in texts:
        for m in tok.tokenize(s):
            m.surface()
            m.part_of_speech()
            m.reading_form()
            m.normalized_form()
            m.dictionary_form()


def run(dictionary, mode, threads, body, texts, shared):
    errors = []

    def work():
        try:
            body(shared or dictionary.tokenizer(mode=mode), texts)
        except Exception as exc:  # noqa: BLE001 - reported, not swallowed
            errors.append(str(exc))

    pool = [threading.Thread(target=work) for _ in range(threads)]
    for t in pool:
        t.start()
    for t in pool:
        t.join()
    if errors:
        raise RuntimeError(errors[0])


def main():
    counts = [int(n) for n in os.environ.get("BENCH_THREADS", "1,2,4,8").split(",")]
    reps = int(os.environ.get("BENCH_THREAD_REPS", "3"))
    dictionary = support.load_dictionary()
    mode = support.MODES["C"]
    results = []

    for corpus, texts in [("sentences", support.sentences()), ("chunks", support.chunks())]:
        chars = sum(len(s) for s in texts)
        tok = dictionary.tokenizer(mode=mode)
        morphemes = sum(len(tok.tokenize(s)) for s in texts)
        for workload, body in [("tokenize", w_tokenize), ("fields5", w_fields5)]:
            for threads in counts:
                for scenario in ("shared", "per_thread"):
                    shared = dictionary.tokenizer(mode=mode) if scenario == "shared" else None
                    cell = {
                        "corpus": corpus,
                        "scenario": scenario,
                        "workload": workload,
                        "threads": threads,
                        "units": len(texts),
                        "chars": chars,
                        "morphemes": morphemes,
                    }
                    label = "%-12s %-9s %-10s %-8s %d threads" % ("sudachipy", corpus, scenario, workload, threads)
                    try:
                        run(dictionary, mode, threads, body, texts, shared)
                        cell["times"] = [
                            support.timed(run, dictionary, mode, threads, body, texts, shared) for _ in range(reps)
                        ]
                        support.log("%s median %.4fs" % (label, support.median(cell["times"])))
                    except RuntimeError as exc:
                        cell["error"] = str(exc)
                        support.log("%s: %s" % (label, exc))
                    results.append(cell)

    support.emit({"impl": "sudachipy", "versions": support.versions(), "results": results})


if __name__ == "__main__":
    main()
