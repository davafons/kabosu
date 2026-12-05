#!/usr/bin/env ruby
# frozen_string_literal: true

#
# Single-thread speed: kabosu over the shared corpus.
#
#   ruby bench/bench_tokenize.rb            # prints JSON
#   ruby --yjit bench/bench_tokenize.rb     # same, under YJIT
#   BENCH_PROFILE=sentences:C:surface ruby bench/bench_tokenize.rb   # see bench/profile
#
# Mirrors bench/py/bench_tokenize.py and `kabosu-bench speed` cell for cell:
# corpus (sentences | chunks) x split mode (A | B | C) x workload
# (tokenize | surface | fields5), plus the kabosu-only workloads of
# Bench::EXTRA_WORKLOADS on builds that have them. See bench/README.md.
#
require_relative "lib/support"
Bench.load_kabosu

WORKLOADS = {
  "tokenize" => ->(tok, texts) { texts.each { |s| tok.tokenize(s) } },
  "surface" => ->(tok, texts) { texts.each { |s| tok.tokenize(s).each { |m| m.surface } } },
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

corpora = { "sentences" => Bench.sentences, "chunks" => Bench.chunks }
# bench/run measures each corpus in its own process (BENCH_CORPUS): what a
# process tokenized before changes how fast it tokenizes next. See README.
corpora.select! { |name, _| name == ENV["BENCH_CORPUS"] } if ENV["BENCH_CORPUS"] && !ENV["BENCH_PROFILE"]
dict = Kabosu::Dictionary.new(config: Bench.config_path, system_dict: Bench.dict_path)

# Profiling mode (bench/profile): repeat one cell for a fixed time, no timing.
#   BENCH_PROFILE=sentences:C:surface BENCH_SECONDS=15 ruby bench/bench_tokenize.rb
if (cell = ENV["BENCH_PROFILE"])
  corpus, mode, workload = cell.split(":")
  texts = corpora.fetch(corpus)
  tok = dict.create(mode: mode.downcase.to_sym)
  body = WORKLOADS.merge(Bench.extra_workloads(tok)).fetch(workload)
  # BENCH_PRELUDE=chunks: first make a few passes over another corpus, to see
  # how the cell behaves in a process that has already done other work.
  3.times { body.call(tok, corpora.fetch(ENV["BENCH_PRELUDE"])) } if ENV["BENCH_PRELUDE"]
  deadline = Bench.now + Float(ENV.fetch("BENCH_SECONDS", "15"))
  passes = 0
  (body.call(tok, texts); passes += 1) while Bench.now < deadline
  Bench.log "#{cell}: #{passes} passes"
  exit
end
results = []

corpora.each do |corpus, texts|
  chars = texts.sum(&:size)
  bytes = texts.sum(&:bytesize)
  Bench::MODES.each do |mode|
    tok = dict.create(mode: mode.downcase.to_sym)
    morphemes = texts.sum { tok.tokenize(_1).size }
    # kabosu-only workloads (bulk readers, tokenize_batch) where the build has them.
    WORKLOADS.merge(Bench.extra_workloads(tok)).each do |workload, body|
      Bench.warmup.times { body.call(tok, texts) }
      GC.start
      times = Array.new(Bench.iterations) { Bench.time { body.call(tok, texts) } }
      results << { "corpus" => corpus, "mode" => mode, "workload" => workload, "times" => times,
                   "units" => texts.size, "chars" => chars, "bytes" => bytes, "morphemes" => morphemes }
      Bench.log format("%-12s %-9s %s %-13s median %.4fs", Bench.impl_name, corpus, mode, workload,
                       Bench.median(times))
    end
  end
end

Bench.emit("impl" => Bench.impl_name, "versions" => Bench.versions, "results" => results)
