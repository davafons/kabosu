#!/usr/bin/env ruby
# frozen_string_literal: true

#
# Concurrency: throughput with 1/2/4/8 Ruby threads, each making one pass over
# a corpus in mode C. Run on both corpora: short sentences mean one GVL
# release and re-acquire every ~32 morphemes, large documents one every ~8000,
# so the gap between the two shows what the per-call release costs.
#
#   shared      one Kabosu::Tokenizer used by every thread (Rails-style)
#   per_thread  one Kabosu::Tokenizer per thread
#
# The extension releases the GVL while sudachi.rs analyses, so "tokenize" can
# scale past one core; "fields5" adds the part that runs under the GVL.
#
#   ruby bench/bench_multithread.rb
#   BENCH_THREADS=1,2,4,8,12 BENCH_THREAD_REPS=3 ruby bench/bench_multithread.rb
#
require_relative "lib/support"
Bench.load_kabosu

counts = ENV.fetch("BENCH_THREADS", "1,2,4,8").split(",").map { Integer(_1) }
reps = Integer(ENV.fetch("BENCH_THREAD_REPS", "3"))
corpora = { "sentences" => Bench.sentences.freeze, "chunks" => Bench.chunks.freeze }
dict = Kabosu::Dictionary.new(config: Bench.config_path, system_dict: Bench.dict_path)

WORKLOADS = {
  "tokenize" => ->(tok, texts) { texts.each { |s| tok.tokenize(s) } },
  "fields5" => lambda { |tok, texts|
    texts.each do |s|
      tok.tokenize(s).each do |m|
        m.surface
        m.part_of_speech
        m.reading_form
        m.normalized_form
        m.dictionary_form
      end
    end
  }
}.freeze

run = lambda do |threads, body, texts, shared|
  Array.new(threads) do
    Thread.new do
      tok = shared || dict.create(mode: :c)
      body.call(tok, texts)
    end
  end.each(&:join)
end

# Profiling mode (bench/profile): repeat one cell for a fixed time, no timing.
#   BENCH_PROFILE=sentences:shared:tokenize:8 BENCH_SECONDS=15 ruby bench/bench_multithread.rb
if (cell = ENV["BENCH_PROFILE"])
  corpus, scenario, workload, threads = cell.split(":")
  shared = scenario == "shared" ? dict.create(mode: :c) : nil
  deadline = Bench.now + Float(ENV.fetch("BENCH_SECONDS", "15"))
  passes = 0
  body = WORKLOADS.merge(Bench.extra_workloads(dict.create(mode: :c))).fetch(workload)
  (run.call(Integer(threads), body, corpora.fetch(corpus), shared); passes += 1) while Bench.now < deadline
  Bench.log "#{cell}: #{passes} passes"
  exit
end

results = []
corpora.each do |corpus, texts|
  chars = texts.sum(&:size)
  morphemes = dict.create(mode: :c).then { |tok| texts.sum { tok.tokenize(_1).size } }
  batch = Bench.extra_workloads(dict.create(mode: :c)).slice("batch", "batch_fields5")
  WORKLOADS.merge(batch).each do |workload, body|
    counts.each do |threads|
      { "shared" => dict.create(mode: :c), "per_thread" => nil }.each do |scenario, shared|
        run.call(threads, body, texts, shared) # warm-up
        times = Array.new(reps) { Bench.time { run.call(threads, body, texts, shared) } }
        results << { "corpus" => corpus, "scenario" => scenario, "workload" => workload, "threads" => threads,
                     "times" => times, "units" => texts.size, "chars" => chars, "morphemes" => morphemes }
        Bench.log format("%-12s %-9s %-10s %-8s %d threads median %.4fs", Bench.impl_name, corpus, scenario,
                         workload, threads, Bench.median(times))
      end
    end
  end
end

Bench.emit("impl" => Bench.impl_name, "versions" => Bench.versions, "results" => results)
