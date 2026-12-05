#!/usr/bin/env ruby
# frozen_string_literal: true

#
# Memory: RSS through the life of a process that loads a dictionary and
# tokenizes the corpus, what holding the results costs, and what Ruby allocates
# per sentence. Peak RSS is taken from outside by bench/run (/usr/bin/time).
#
#   ruby bench/bench_memory.rb               # RSS through the process's life
#   ruby bench/bench_memory.rb allocations   # Ruby allocations per sentence
#
# Two separate processes, because counting allocations runs with the GC off and
# would inflate the peak RSS of the first.
#
require_relative "lib/support"

ALLOCATIONS = ARGV.first == "allocations"

phases = []
mark = ->(name) { phases << { "name" => name, "rss_mb" => Bench.rss_mb } }
collect = -> { 3.times { GC.start } }

mark["start"]
Bench.load_kabosu
sentences = Bench.sentences
mark["runtime_loaded"]

dict = Kabosu::Dictionary.new(config: Bench.config_path, system_dict: Bench.dict_path)
mark["dict_loaded"]

read5 = lambda do |m|
  m.surface
  m.part_of_speech
  m.reading_form
  m.normalized_form
  m.dictionary_form
end
fields5 = ->(tok, texts) { texts.each { |s| tok.tokenize(s).each(&read5) } }

tok = dict.create(mode: :c)
tok.tokenize(sentences.first).each(&read5)
mark["first_tokenize"]

unless ALLOCATIONS
  fields5.call(tok, sentences)
  mark["after_1_pass"]
  4.times { fields5.call(tok, sentences) }
  collect.call
  mark["after_5_passes"]
  soak = Integer(ENV.fetch("BENCH_SOAK_SENTENCES", "1000000"))
  (soak.fdiv(sentences.size).ceil - 5).times { fields5.call(tok, sentences) }
  collect.call
  mark["after_soak"]

  # ── Holding results ──────────────────────────────────────────────────────────
  slots = -> { GC.stat(:heap_live_slots) }

  collect.call
  before_rss = Bench.rss_mb
  before_slots = slots.call
  held = sentences.map { tok.tokenize(_1) }
  collect.call
  lists_only = { "rss_delta_mb" => Bench.rss_mb - before_rss, "live_objects" => slots.call - before_slots }
  mark["holding_lists"]

  morphemes = 0
  held.each { |list| list.each { |m| read5.call(m); morphemes += 1 } }
  collect.call
  with_fields = { "rss_delta_mb" => Bench.rss_mb - before_rss, "live_objects" => slots.call - before_slots }
  mark["holding_results"]

  held = nil
  collect.call
  mark["results_dropped"]

  Bench.emit(
    "impl" => Bench.impl_name, "versions" => Bench.versions, "phases" => phases,
    "held" => { "morphemes" => morphemes, "lists_only" => lists_only, "with_fields" => with_fields }
  )
  exit
end

# ── Allocations per sentence ─────────────────────────────────────────────────
# Same counting rule as test/allocation/measure.rb: GC off, and
# GC.stat(:total_allocated_objects), which itself allocates nothing.
def allocated
  GC.start
  GC.disable
  before = GC.stat(:total_allocated_objects)
  yield
  GC.stat(:total_allocated_objects) - before
ensure
  GC.enable
end

workloads = {
  "tokenize" => ->(texts) { texts.each { |s| tok.tokenize(s) } },
  "surface" => ->(texts) { texts.each { |s| tok.tokenize(s).each { |m| m.surface } } },
  "fields5" => ->(texts) { fields5.call(tok, texts) },
  "surfaces_bulk" => ->(texts) { texts.each { |s| tok.tokenize(s).surfaces } }
}

sample = sentences.first(2000)
sample_morphemes = sample.sum { tok.tokenize(_1).size }
allocations = workloads.to_h do |name, body|
  body.call(sample) # warm caches (POS arrays, inline caches)
  objects = allocated { body.call(sample) }
  [name, { "objects_per_sentence" => objects.fdiv(sample.size), "objects_per_morpheme" => objects.fdiv(sample_morphemes) }]
end

# Bytes need memory_profiler, which is optional (not in the gemspec).
begin
  require "memory_profiler"
  workloads.each do |name, body|
    report = MemoryProfiler.report { body.call(sample) }
    allocations[name]["bytes_per_sentence"] = report.total_allocated_memsize.fdiv(sample.size)
    allocations[name]["retained_objects"] = report.total_retained
    allocations[name]["by_class"] = report.allocated_objects_by_class.first(6).to_h do |row|
      [row[:data], row[:count].fdiv(sample.size).round(2)]
    end
  end
rescue LoadError
  Bench.log "memory_profiler not installed: skipping allocated bytes"
end

Bench.emit(
  "impl" => Bench.impl_name,
  "allocations" => { "sentences" => sample.size, "morphemes" => sample_morphemes, "workloads" => allocations }
)
