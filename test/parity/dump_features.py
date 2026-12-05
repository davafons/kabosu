"""Dump what SudachiPy returns for the feature-parity cases, as one JSON document.

Usage: dump_features.py <cases.json> <dict_path> <resource_dir> <config_path> <user_dict_path>

The companion of dump_sudachipy.py: that one covers plain tokenization of the
shared corpus, this one everything else both bindings offer (edge-case inputs,
Morpheme.split, lookups, normalization, OOV morphemes, field subsets, form
morphemes, POS matchers, entries, user dictionaries). test/parity/records.rb
builds the same records from kabosu; keep the two in step.
"""

import hashlib
import json
import sys

from sudachipy import Dictionary, SplitMode
from sudachipy.errors import SudachiError

MODES = {"A": SplitMode.A, "B": SplitMode.B, "C": SplitMode.C}

# Results whose canonical form is longer than this many characters are stored
# as a count and a digest instead of verbatim.
DIGEST_OVER = 4000


def expand(text):
    if isinstance(text, str):
        return text
    return text["repeat"] * text["times"] + text["suffix"]


def record(m):
    return [
        m.surface(),
        m.begin(),  # SudachiPy offsets are in characters
        m.end(),
        len(m),
        m.word_id(),
        m.dictionary_id(),
        m.is_oov(),
        m.part_of_speech_id(),
        list(m.part_of_speech()),
        m.dictionary_form(),
        m.normalized_form(),
        m.reading_form(),
        list(m.synonym_group_ids()),
        m.user_data(),
    ]


def span(m):
    return [m.surface(), m.begin(), m.end(), m.word_id()]


def canonical(value):
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, list):
        return ",".join(canonical(v) for v in value)
    return str(value)


def compact(records):
    """Small results verbatim; large ones as a digest of their canonical form."""
    text = "\n".join("\x1f".join(canonical(field) for field in r) for r in records)
    if len(text) <= DIGEST_OVER:
        return {"records": records}
    return {"count": len(records), "sha256": hashlib.sha256(text.encode("utf-8")).hexdigest()}


def tokenize(d, cases):
    out = {}
    for name, mode in MODES.items():
        tok = d.tokenizer(mode=mode)
        results = []
        for text in map(expand, cases["tokenize"]):
            try:
                results.append(compact([record(m) for m in tok.tokenize(text)]))
            except SudachiError:
                results.append({"error": True})
        out[name] = results
    return out


def split(d, cases):
    """Morpheme.split of every mode-C morpheme, with SudachiPy's default
    add_single=False: an unsplittable morpheme gives an empty list.

    add_single=True is not recorded. In SudachiPy 0.7.0 it panics for an
    unsplittable morpheme of a tokenized list (the copied node is left pointing
    at an empty input buffer), so there is nothing to compare against; the
    Ruby side checks instead that it is the default result, or the morpheme
    itself when that is empty.
    """
    tok = d.tokenizer(mode=SplitMode.C)
    return {
        name: [[[span(p) for p in m.split(MODES[name])] for m in tok.tokenize(text)] for text in cases["split"]]
        for name in ("A", "B")
    }


def forms(d, cases):
    tok = d.tokenizer(mode=SplitMode.C)
    return [
        [
            [span(m.dictionary_form_morpheme()), span(m.normalized_form_morpheme())]
            for m in tok.tokenize(text)
        ]
        for text in cases["fields_texts"]
    ]


def entry(m):
    """A dictionary hit, minus the offsets and surface.

    SudachiPy's lookup reports those against the NORMALIZED query, kabosu
    against the original one, so they are compared separately.
    """
    return record(m)[4:]


def lookups(d, cases):
    return {
        "lookup": {q: [entry(m) for m in d.lookup(q)] for q in cases["lookup"]},
        "lookup_all_entries": {
            q: [
                record(m) + [[span(p) for p in m.split(SplitMode.A)]]
                for m in d.lookup_all_entries(q)
            ]
            for q in cases["lookup_all_entries"]
        },
    }


def oov(d, cases):
    pos_ids = {tuple(d.pos_of(i)): i for i in range(20000) if d.pos_of(i) is not None}
    out = []
    for case in cases["oov"]:
        m = d.oov_morpheme(
            pos_ids[tuple(case["pos"])],
            case["surface"],
            reading=case.get("reading"),
            normalized_form=case.get("normalized_form"),
            dictionary_form=case.get("dictionary_form"),
        )
        out.append(
            {
                "record": record(m),
                "split_a": [span(p) for p in m.split(SplitMode.A)],
                "split_a_add_single": [span(p) for p in m.split(SplitMode.A, add_single=True)],
                "dictionary_form_morpheme": span(m.dictionary_form_morpheme()),
            }
        )
    return out


def fields(d, cases):
    out = []
    for subset in cases["fields"]:
        for name in ("A", "C"):
            tok = d.tokenizer(mode=MODES[name], fields=set(subset))
            out.append(
                {
                    "fields": subset,
                    "mode": name,
                    "records": [[record(m) for m in tok.tokenize(t)] for t in cases["fields_texts"]],
                    "split_a": [
                        [[span(p) for p in m.split(SplitMode.A)] for m in tok.tokenize(t)]
                        for t in cases["fields_texts"]
                    ],
                }
            )
    return out


def pos_matchers(d, cases):
    out = []
    for patterns in cases["pos_matcher"]:
        matcher = d.pos_matcher([tuple(p) for p in patterns])
        nouns = d.pos_matcher([("名詞",)])
        out.append(
            {
                "patterns": patterns,
                "matched": [list(pos) for pos in matcher],
                "inverted": len(~matcher),
                "or_nouns": len(matcher | nouns),
                "and_nouns": len(matcher & nouns),
                "minus_nouns": len(matcher - nouns),
            }
        )
    last = max(i for i in range(20000) if d.pos_of(i) is not None)
    return {
        "matchers": out,
        "pos_of": {str(i): (list(d.pos_of(i)) if d.pos_of(i) else None) for i in (0, 1, last, last + 1)},
        "pos_count": last + 1,
    }


def user_dictionary(config_path, resource_dir, dict_path, user_dict_path, cases):
    with open(config_path, encoding="utf-8") as fh:
        config = json.load(fh)
    config["userDict"] = [user_dict_path]
    d = Dictionary(config_path=json.dumps(config), resource_dir=resource_dir, dict=dict_path)
    tok = d.tokenizer(mode=SplitMode.C)
    last = max(i for i in range(20000) if d.pos_of(i) is not None)
    return {
        "records": [[record(m) for m in tok.tokenize(t)] for t in cases["user_dict_texts"]],
        "split_a": [
            [[span(p) for p in m.split(SplitMode.A)] for m in tok.tokenize(t)]
            for t in cases["user_dict_texts"]
        ],
        "lookup": {q: [entry(m) for m in d.lookup(q)] for q in cases["user_dict_lookup"]},
        "last_pos": list(d.pos_of(last)),
        "pos_count": last + 1,
    }


def main():
    cases_path, dict_path, resource_dir, config_path, user_dict_path = sys.argv[1:6]
    with open(cases_path, encoding="utf-8") as fh:
        cases = json.load(fh)

    d = Dictionary(config_path=config_path, resource_dir=resource_dir, dict=dict_path)
    normalizer = d.text_normalizer()
    features = {
        "tokenize": tokenize(d, cases),
        "split": split(d, cases),
        "forms": forms(d, cases),
        **lookups(d, cases),
        "normalize": {text: normalizer.normalize(text) for text in cases["normalize"]},
        "oov": oov(d, cases),
        "fields": fields(d, cases),
        "pos": pos_matchers(d, cases),
        "entries": [[m.word_id(), m.surface()] for _, m in zip(range(300), d.entries())],
        "user_dictionary": user_dictionary(config_path, resource_dir, dict_path, user_dict_path, cases),
    }
    # One section per line: compact, and a regenerated fixture still diffs by section.
    sections = [
        json.dumps(name) + ": " + json.dumps(value, ensure_ascii=False, separators=(",", ":"))
        for name, value in features.items()
    ]
    sys.stdout.write("{\n" + ",\n".join(sections) + "\n}\n")


if __name__ == "__main__":
    main()
