//! Raw sudachi.rs runner for the kabosu benchmark suite: the floor that the
//! Ruby and Python bindings are measured against.
//!
//!   kabosu-bench <speed|memory|churn|threads>
//!
//! Inputs come from the BENCH_* environment variables set by bench/run, and
//! the result is written as JSON to BENCH_OUT (or stdout).
//!
//! The main implementation ("rust") drives a `StatefulTokenizer` exactly the
//! way ext/kabosu/src/tokenizer.rs and SudachiPy do: reset, push_str,
//! do_tokenize, then collect into a fresh `MorphemeList`. "rust-stateless" is
//! the `StatelessTokenizer` convenience API, kept as an extra line because it
//! is what this benchmark used to measure.

use std::env;
use std::fs;
use std::hint::black_box;
use std::path::Path;
use std::process::Command;
use std::sync::Arc;
use std::thread;
use std::time::Instant;

use serde_json::{json, Value};
use sudachi::analysis::stateful_tokenizer::StatefulTokenizer;
use sudachi::analysis::stateless_tokenizer::StatelessTokenizer;
use sudachi::analysis::{Mode, Tokenize};
use sudachi::config::ConfigBuilder;
use sudachi::dic::dictionary::JapaneseDictionary;
use sudachi::prelude::MorphemeList;

type Dict = Arc<JapaneseDictionary>;

const MODES: [(&str, Mode); 3] = [("A", Mode::A), ("B", Mode::B), ("C", Mode::C)];

#[derive(Clone, Copy)]
enum Workload {
    Tokenize,
    Surface,
    Fields5,
}

const WORKLOADS: [(&str, Workload); 3] = [
    ("tokenize", Workload::Tokenize),
    ("surface", Workload::Surface),
    ("fields5", Workload::Fields5),
];

fn var(name: &str) -> String {
    env::var(name).unwrap_or_else(|_| panic!("{name} is not set; run this through bench/run"))
}

fn var_usize(name: &str, default: usize) -> usize {
    env::var(name)
        .ok()
        .map_or(default, |v| v.parse().expect(name))
}

fn read_lines(name: &str) -> Vec<String> {
    fs::read_to_string(var(name))
        .expect("corpus file")
        .split('\n')
        .filter(|l| !l.is_empty())
        .map(str::to_string)
        .collect()
}

/// The opening sentences of the corpus, about 1000 characters: the same text
/// bench/lib/support.rb and bench/py/support.py build.
fn churn_text() -> String {
    let mut text = String::new();
    for s in read_lines("BENCH_SENTENCES") {
        if text.chars().count() >= 1000 {
            break;
        }
        text.push_str(&s);
    }
    text
}

// Same construction as ext/kabosu/src/dictionary.rs.
fn load_dictionary() -> Dict {
    let cfg = ConfigBuilder::from_opt_file(Some(Path::new(&var("BENCH_CONFIG"))))
        .expect("config")
        .system_dict(var("BENCH_DICT"))
        .push_embedded()
        .build();
    Arc::new(JapaneseDictionary::from_cfg(&cfg).expect("dictionary"))
}

fn rss_mb() -> f64 {
    let out = Command::new("ps")
        .args(["-o", "rss=", "-p", &std::process::id().to_string()])
        .output()
        .expect("ps");
    String::from_utf8_lossy(&out.stdout)
        .trim()
        .parse::<f64>()
        .unwrap_or(0.0)
        / 1024.0
}

fn median(times: &[f64]) -> f64 {
    let mut v = times.to_vec();
    v.sort_by(|a, b| a.partial_cmp(b).unwrap());
    v[v.len() / 2]
}

/// Reads what the workload asks for and returns a number that depends on it, so
/// the optimizer cannot drop the field access.
fn touch(list: &MorphemeList<Dict>, workload: Workload) -> usize {
    match workload {
        Workload::Tokenize => list.len(),
        Workload::Surface => list.iter().map(|m| black_box(m.surface()).len()).sum(),
        Workload::Fields5 => list
            .iter()
            .map(|m| {
                black_box(m.surface()).len()
                    + black_box(m.part_of_speech()).len()
                    + black_box(m.reading_form()).len()
                    + black_box(m.normalized_form()).len()
                    + black_box(m.dictionary_form()).len()
            })
            .sum(),
    }
}

fn analyze(tok: &mut StatefulTokenizer<Dict>, dict: &Dict, text: &str) -> MorphemeList<Dict> {
    tok.reset().push_str(text);
    tok.do_tokenize().expect("tokenize");
    let mut list = MorphemeList::empty(dict.clone());
    list.collect_results(tok).expect("collect");
    list
}

fn pass_stateful(
    tok: &mut StatefulTokenizer<Dict>,
    dict: &Dict,
    texts: &[String],
    workload: Workload,
) -> usize {
    texts
        .iter()
        .map(|s| touch(&analyze(tok, dict, s), workload))
        .sum()
}

fn pass_stateless(
    tok: &StatelessTokenizer<Dict>,
    mode: Mode,
    texts: &[String],
    workload: Workload,
) -> usize {
    texts
        .iter()
        .map(|s| touch(&tok.tokenize(s, mode, false).expect("tokenize"), workload))
        .sum()
}

fn measure(iters: usize, warmup: usize, mut body: impl FnMut() -> usize) -> Vec<f64> {
    for _ in 0..warmup {
        black_box(body());
    }
    (0..iters)
        .map(|_| {
            let start = Instant::now();
            black_box(body());
            start.elapsed().as_secs_f64()
        })
        .collect()
}

fn versions() -> Value {
    json!({ "sudachi.rs": "0.7.0" })
}

fn speed() -> Vec<Value> {
    let iters = var_usize("BENCH_ITERS", 5);
    let warmup = var_usize("BENCH_WARMUP", 2);
    let dict = load_dictionary();
    let only = env::var("BENCH_CORPUS").ok();
    let corpora: Vec<(&str, Vec<String>)> =
        [("sentences", "BENCH_SENTENCES"), ("chunks", "BENCH_CHUNKS")]
            .into_iter()
            .filter(|(name, _)| only.as_deref().is_none_or(|o| o == *name))
            .map(|(name, file)| (name, read_lines(file)))
            .collect();
    let mut stateful = Vec::new();
    let mut stateless = Vec::new();

    for (corpus, texts) in &corpora {
        let chars: usize = texts.iter().map(|s| s.chars().count()).sum();
        let bytes: usize = texts.iter().map(String::len).sum();
        for (mode_name, mode) in MODES {
            let mut tok = StatefulTokenizer::new(dict.clone(), mode);
            let shared = StatelessTokenizer::new(dict.clone());
            let morphemes = pass_stateful(&mut tok, &dict, texts, Workload::Tokenize);
            for (name, workload) in WORKLOADS {
                let cell = |times: &[f64]| {
                    json!({ "corpus": corpus, "mode": mode_name, "workload": name, "times": times,
                            "units": texts.len(), "chars": chars, "bytes": bytes, "morphemes": morphemes })
                };
                let t = measure(iters, warmup, || {
                    pass_stateful(&mut tok, &dict, texts, workload)
                });
                eprintln!(
                    "{:<12} {:<9} {} {:<13} median {:.4}s",
                    "rust",
                    corpus,
                    mode_name,
                    name,
                    median(&t)
                );
                stateful.push(cell(&t));
                let t = measure(iters, warmup, || {
                    pass_stateless(&shared, mode, texts, workload)
                });
                stateless.push(cell(&t));
            }
        }
    }

    vec![
        json!({ "impl": "rust", "versions": versions(), "results": stateful }),
        json!({ "impl": "rust-stateless", "versions": versions(), "results": stateless }),
    ]
}

/// Passes over the corpus that add up to BENCH_SOAK_SENTENCES sentences.
fn soak_passes(sentences: usize) -> usize {
    var_usize("BENCH_SOAK_SENTENCES", 1_000_000).div_ceil(sentences)
}

fn memory() -> Vec<Value> {
    let mut phases = vec![json!({ "name": "start", "rss_mb": rss_mb() })];
    let mut mark = |name: &str| phases.push(json!({ "name": name, "rss_mb": rss_mb() }));
    let texts = read_lines("BENCH_SENTENCES");
    mark("runtime_loaded");
    let dict = load_dictionary();
    mark("dict_loaded");
    let mut tok = StatefulTokenizer::new(dict.clone(), Mode::C);
    black_box(touch(
        &analyze(&mut tok, &dict, &texts[0]),
        Workload::Fields5,
    ));
    mark("first_tokenize");
    black_box(pass_stateful(&mut tok, &dict, &texts, Workload::Fields5));
    mark("after_1_pass");
    for _ in 0..4 {
        black_box(pass_stateful(&mut tok, &dict, &texts, Workload::Fields5));
    }
    mark("after_5_passes");
    for _ in 5..soak_passes(texts.len()) {
        black_box(pass_stateful(&mut tok, &dict, &texts, Workload::Fields5));
    }
    mark("after_soak");
    let before = rss_mb();
    let held: Vec<MorphemeList<Dict>> = texts.iter().map(|s| analyze(&mut tok, &dict, s)).collect();
    let morphemes: usize = held
        .iter()
        .map(|l| touch(l, Workload::Fields5).min(1) * l.len())
        .sum();
    mark("holding_lists");
    let held_delta = rss_mb() - before;
    drop(held);
    mark("results_dropped");
    vec![
        json!({ "impl": "rust", "versions": versions(), "phases": phases,
                 "held": { "morphemes": morphemes, "lists_only": { "rss_delta_mb": held_delta } } }),
    ]
}

fn churn() -> Vec<Value> {
    let tokenizers = var_usize("BENCH_CHURN_TOKENIZERS", 5000);
    let dicts = var_usize("BENCH_CHURN_DICTS", 20);
    let step = (tokenizers / 20).max(1);
    let text = churn_text();
    let sample = |i: usize| json!({ "iteration": i, "rss_mb": rss_mb() });

    let dict = load_dictionary();
    black_box(
        analyze(
            &mut StatefulTokenizer::new(dict.clone(), Mode::C),
            &dict,
            &text,
        )
        .len(),
    );
    let mut tok_samples = vec![sample(0)];
    let mut tok_seconds = 0.0;
    let mut start = Instant::now();
    for i in 1..=tokenizers {
        let mut tok = StatefulTokenizer::new(dict.clone(), Mode::C);
        black_box(analyze(&mut tok, &dict, &text).len());
        if i % step == 0 {
            tok_seconds += start.elapsed().as_secs_f64();
            tok_samples.push(sample(i));
            start = Instant::now();
        }
    }
    tok_seconds += start.elapsed().as_secs_f64();
    drop(dict);

    let mut dict_samples = vec![sample(0)];
    let mut dict_seconds = 0.0;
    for i in 1..=dicts {
        let start = Instant::now();
        let dict = load_dictionary();
        let mut tok = StatefulTokenizer::new(dict.clone(), Mode::C);
        black_box(analyze(&mut tok, &dict, &text).len());
        drop(tok);
        drop(dict);
        dict_seconds += start.elapsed().as_secs_f64();
        dict_samples.push(sample(i));
    }

    vec![
        json!({ "impl": "rust", "versions": versions(), "text_chars": text.chars().count(),
                 "tokenizer_churn": { "iterations": tokenizers, "seconds": tok_seconds, "samples": tok_samples },
                 "dictionary_churn": { "iterations": dicts, "seconds": dict_seconds, "samples": dict_samples } }),
    ]
}

fn threads() -> Vec<Value> {
    let reps = var_usize("BENCH_THREAD_REPS", 3);
    let counts: Vec<usize> = env::var("BENCH_THREADS")
        .unwrap_or_else(|_| "1,2,4,8".into())
        .split(',')
        .map(|n| n.parse().expect("BENCH_THREADS"))
        .collect();
    let dict = load_dictionary();
    let mut results = Vec::new();

    for (corpus, file) in [("sentences", "BENCH_SENTENCES"), ("chunks", "BENCH_CHUNKS")] {
        let texts = Arc::new(read_lines(file));
        let chars: usize = texts.iter().map(|s| s.chars().count()).sum();
        let morphemes = pass_stateful(
            &mut StatefulTokenizer::new(dict.clone(), Mode::C),
            &dict,
            &texts,
            Workload::Tokenize,
        );
        for (name, workload) in [
            ("tokenize", Workload::Tokenize),
            ("fields5", Workload::Fields5),
        ] {
            for &n in &counts {
                // One StatefulTokenizer per thread: what kabosu does under the hood.
                let per_thread = measure(reps, 1, || {
                    let handles: Vec<_> = (0..n)
                        .map(|_| {
                            let (dict, texts) = (dict.clone(), texts.clone());
                            thread::spawn(move || {
                                let mut tok = StatefulTokenizer::new(dict.clone(), Mode::C);
                                pass_stateful(&mut tok, &dict, &texts, workload)
                            })
                        })
                        .collect();
                    handles.into_iter().map(|h| h.join().unwrap()).sum()
                });
                // One StatelessTokenizer shared by every thread.
                let shared_tok = Arc::new(StatelessTokenizer::new(dict.clone()));
                let shared = measure(reps, 1, || {
                    let handles: Vec<_> = (0..n)
                        .map(|_| {
                            let (tok, texts) = (shared_tok.clone(), texts.clone());
                            thread::spawn(move || pass_stateless(&tok, Mode::C, &texts, workload))
                        })
                        .collect();
                    handles.into_iter().map(|h| h.join().unwrap()).sum()
                });
                for (scenario, times) in [("per_thread", per_thread), ("shared", shared)] {
                    eprintln!(
                        "{:<12} {:<9} {:<10} {:<8} {} threads median {:.4}s",
                        "rust",
                        corpus,
                        scenario,
                        name,
                        n,
                        median(&times)
                    );
                    results.push(json!({ "corpus": corpus, "scenario": scenario, "workload": name, "threads": n,
                                         "times": times, "units": texts.len(), "chars": chars,
                                         "morphemes": morphemes }));
                }
            }
        }
    }
    vec![json!({ "impl": "rust", "versions": versions(), "results": results })]
}

fn main() {
    let payload = match env::args().nth(1).as_deref() {
        Some("speed") => speed(),
        Some("memory") => memory(),
        Some("churn") => churn(),
        Some("threads") => threads(),
        _ => {
            eprintln!("Usage: kabosu-bench <speed|memory|churn|threads>  (inputs via BENCH_* env, see bench/run)");
            std::process::exit(1);
        }
    };
    let text = serde_json::to_string(&payload).unwrap();
    match env::var("BENCH_OUT") {
        Ok(path) => fs::write(path, text).expect("write BENCH_OUT"),
        Err(_) => println!("{text}"),
    }
}
