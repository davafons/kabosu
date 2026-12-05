"""Shared plumbing for the SudachiPy benchmark scripts.

Inputs come from the BENCH_* environment variables that bench/run sets, so the
dictionary file, config, resource directory and corpus files are exactly the
ones kabosu and the Rust runner get.
"""

import json
import os
import statistics
import subprocess
import sys
import time

import sudachipy
from sudachipy import Dictionary, SplitMode

MODES = {"A": SplitMode.A, "B": SplitMode.B, "C": SplitMode.C}


def env(name):
    try:
        return os.environ[name]
    except KeyError:
        sys.exit(f"{name} is not set; run this through bench/run")


def read_lines(path):
    with open(path, encoding="utf-8") as fh:
        return [line for line in fh.read().split("\n") if line]


def sentences():
    return read_lines(env("BENCH_SENTENCES"))


def chunks():
    return read_lines(env("BENCH_CHUNKS"))


def churn_text():
    text = ""
    for s in sentences():
        if len(text) >= 1000:
            break
        text += s
    return text


def load_dictionary():
    return Dictionary(
        config_path=env("BENCH_CONFIG"),
        resource_dir=env("BENCH_RESOURCES"),
        dict=env("BENCH_DICT"),
    )


def iterations():
    return int(os.environ.get("BENCH_ITERS", "5"))


def warmup():
    return int(os.environ.get("BENCH_WARMUP", "2"))


def timed(fn, *args):
    t = time.perf_counter()
    fn(*args)
    return time.perf_counter() - t


def rss_mb():
    out = subprocess.run(
        ["ps", "-o", "rss=", "-p", str(os.getpid())], capture_output=True, text=True
    ).stdout
    return int(out.strip() or 0) / 1024.0


def median(values):
    return statistics.median(values)


def versions():
    gil = getattr(sys, "_is_gil_enabled", lambda: True)()
    return {"sudachipy": sudachipy.__version__, "python": sys.version.split()[0], "gil": gil}


def emit(payload):
    out = os.environ.get("BENCH_OUT")
    if out:
        with open(out, "w", encoding="utf-8") as fh:
            json.dump(payload, fh)
    else:
        print(json.dumps(payload, indent=2, ensure_ascii=False))


def log(msg):
    print(msg, file=sys.stderr, flush=True)
