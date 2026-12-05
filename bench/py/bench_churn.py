"""Churn: the SudachiPy twin of bench/bench_churn.rb. Run through bench/run."""

import gc
import os
import time

import support

TEXT = support.churn_text()


def sample(iteration):
    gc.collect()
    return {"iteration": iteration, "rss_mb": support.rss_mb()}


def main():
    tokenizers = int(os.environ.get("BENCH_CHURN_TOKENIZERS", "5000"))
    dicts = int(os.environ.get("BENCH_CHURN_DICTS", "20"))
    step = max(tokenizers // 20, 1)

    dictionary = support.load_dictionary()
    len(dictionary.tokenizer().tokenize(TEXT))
    tok_samples = [sample(0)]
    sampling = 0.0
    start = time.perf_counter()
    for i in range(1, tokenizers + 1):
        len(dictionary.tokenizer().tokenize(TEXT))
        if i % step == 0:
            t = time.perf_counter()
            tok_samples.append(sample(i))
            sampling += time.perf_counter() - t
    tok_seconds = time.perf_counter() - start - sampling
    support.log(
        "%-12s tokenizer churn  x%d: %.0f MB -> %.0f MB"
        % ("sudachipy", tokenizers, tok_samples[0]["rss_mb"], tok_samples[-1]["rss_mb"])
    )
    del dictionary

    dict_samples = [sample(0)]
    sampling = 0.0
    start = time.perf_counter()
    for i in range(1, dicts + 1):
        len(support.load_dictionary().tokenizer().tokenize(TEXT))
        t = time.perf_counter()
        dict_samples.append(sample(i))
        sampling += time.perf_counter() - t
    dict_seconds = time.perf_counter() - start - sampling
    support.log(
        "%-12s dictionary churn x%d: %.0f MB -> %.0f MB"
        % ("sudachipy", dicts, dict_samples[0]["rss_mb"], dict_samples[-1]["rss_mb"])
    )

    support.emit(
        {
            "impl": "sudachipy",
            "versions": support.versions(),
            "text_chars": len(TEXT),
            "tokenizer_churn": {"iterations": tokenizers, "seconds": tok_seconds, "samples": tok_samples},
            "dictionary_churn": {"iterations": dicts, "seconds": dict_seconds, "samples": dict_samples},
        }
    )


if __name__ == "__main__":
    main()
