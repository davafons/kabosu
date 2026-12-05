"""Single-thread speed: SudachiPy over the shared corpus.

Mirrors bench/bench_tokenize.rb cell for cell. Run through bench/run.
"""

import gc
import os

import support


def w_tokenize(tok, texts):
    for s in texts:
        tok.tokenize(s)


def w_surface(tok, texts):
    for s in texts:
        for m in tok.tokenize(s):
            m.surface()


def w_fields5(tok, texts):
    for s in texts:
        for m in tok.tokenize(s):
            m.surface()
            m.part_of_speech()
            m.reading_form()
            m.normalized_form()
            m.dictionary_form()


WORKLOADS = {"tokenize": w_tokenize, "surface": w_surface, "fields5": w_fields5}


def main():
    corpora = {"sentences": support.sentences(), "chunks": support.chunks()}
    only = os.environ.get("BENCH_CORPUS")
    if only:
        corpora = {only: corpora[only]}
    dictionary = support.load_dictionary()
    results = []
    for corpus, texts in corpora.items():
        chars = sum(len(s) for s in texts)
        nbytes = sum(len(s.encode("utf-8")) for s in texts)
        for mode_name, mode in support.MODES.items():
            tok = dictionary.tokenizer(mode=mode)
            morphemes = sum(len(tok.tokenize(s)) for s in texts)
            for workload, body in WORKLOADS.items():
                for _ in range(support.warmup()):
                    body(tok, texts)
                gc.collect()
                times = [support.timed(body, tok, texts) for _ in range(support.iterations())]
                results.append(
                    {
                        "corpus": corpus,
                        "mode": mode_name,
                        "workload": workload,
                        "times": times,
                        "units": len(texts),
                        "chars": chars,
                        "bytes": nbytes,
                        "morphemes": morphemes,
                    }
                )
                support.log(
                    "%-12s %-9s %s %-13s median %.4fs"
                    % ("sudachipy", corpus, mode_name, workload, support.median(times))
                )
    support.emit({"impl": "sudachipy", "versions": support.versions(), "results": results})


if __name__ == "__main__":
    main()
