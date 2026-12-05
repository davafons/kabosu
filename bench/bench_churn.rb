#!/usr/bin/env ruby
# frozen_string_literal: true

#
# Churn: does memory come back when tokenizers and dictionaries are dropped?
#
#   (a) tokenizer churn:  dict.create.tokenize(text), BENCH_CHURN_TOKENIZERS times
#   (b) dictionary churn: Dictionary.new + tokenize + drop, BENCH_CHURN_DICTS times
#
# RSS is sampled after a full GC, so growth here is memory the GC cannot get
# back, not garbage waiting to be collected. A healthy build is flat.
#
#   ruby bench/bench_churn.rb
#
require_relative "lib/support"
Bench.load_kabosu

TEXT = Bench.churn_text.freeze
tokenizers = Integer(ENV.fetch("BENCH_CHURN_TOKENIZERS", "5000"))
dicts = Integer(ENV.fetch("BENCH_CHURN_DICTS", "20"))
step = [tokenizers / 20, 1].max

sample = lambda do |iteration|
  3.times { GC.start }
  { "iteration" => iteration, "rss_mb" => Bench.rss_mb }
end

new_dict = -> { Kabosu::Dictionary.new(config: Bench.config_path, system_dict: Bench.dict_path) }

dict = new_dict.call
dict.create.tokenize(TEXT).size
tok_samples = [sample.call(0)]
sampling = 0.0
tok_seconds = Bench.time do
  1.upto(tokenizers) do |i|
    dict.create.tokenize(TEXT).size
    sampling += Bench.time { tok_samples << sample.call(i) } if (i % step).zero?
  end
end - sampling
Bench.log format("%-12s tokenizer churn  x%d: %.0f MB -> %.0f MB", Bench.impl_name, tokenizers,
                 tok_samples.first["rss_mb"], tok_samples.last["rss_mb"])
dict = nil

dict_samples = [sample.call(0)]
sampling = 0.0
dict_seconds = Bench.time do
  1.upto(dicts) do |i|
    new_dict.call.create.tokenize(TEXT).size
    sampling += Bench.time { dict_samples << sample.call(i) }
  end
end - sampling
Bench.log format("%-12s dictionary churn x%d: %.0f MB -> %.0f MB", Bench.impl_name, dicts,
                 dict_samples.first["rss_mb"], dict_samples.last["rss_mb"])

Bench.emit(
  "impl" => Bench.impl_name, "versions" => Bench.versions, "text_chars" => TEXT.size,
  "tokenizer_churn" => { "iterations" => tokenizers, "seconds" => tok_seconds, "samples" => tok_samples },
  "dictionary_churn" => { "iterations" => dicts, "seconds" => dict_seconds, "samples" => dict_samples }
)
