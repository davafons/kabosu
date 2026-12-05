# frozen_string_literal: true

# Shared plumbing for the Ruby benchmark scripts: locating the build under test,
# the dictionary and the corpus files, plus timing, RSS and JSON helpers.
#
# Every script runs standalone (`ruby bench/bench_tokenize.rb`) and under
# `bench/run`, which passes the same inputs to the Python and Rust runners
# through BENCH_* environment variables.

require "json"
require "fileutils"

module Bench
  BENCH_DIR = File.expand_path("..", __dir__)
  ROOT_DIR = File.expand_path("..", BENCH_DIR)
  FIXTURES_DIR = File.join(BENCH_DIR, "fixtures")
  CORPUS = File.join(FIXTURES_DIR, "wagahai.txt")
  # sudachi.rs rejects inputs over 49149 bytes, so "one large document" is the
  # corpus cut into the fewest pieces that stay under this.
  CHUNK_BYTES = 40_000
  MODES = %w[A B C].freeze

  module_function

  # KABOSU_LIB points the benchmarks at another checkout's lib/ (e.g. to compare
  # two builds without rebuilding in place).
  def lib_dir
    ENV["KABOSU_LIB"] || File.join(ROOT_DIR, "lib")
  end

  def load_kabosu
    $LOAD_PATH.unshift(lib_dir) unless $LOAD_PATH.include?(lib_dir)
    require "kabosu"
  end

  def dict_path
    ENV["BENCH_DICT"] || ENV["KABOSU_DICT"] || begin
      load_kabosu
      manager = Kabosu::DictManager.new
      manager.readable.any? { _1[:edition] == "core" } ? manager.find(edition: "core") : manager.find
    end
  end

  def resources_dir
    ENV["BENCH_RESOURCES"] || File.join(lib_dir, "kabosu", "resources")
  end

  def config_path
    ENV["BENCH_CONFIG"] || File.join(resources_dir, "sudachi.json")
  end

  def sentences_path
    ENV["BENCH_SENTENCES"] || File.join(FIXTURES_DIR, "sentences.txt")
  end

  def chunks_path
    ENV["BENCH_CHUNKS"] || File.join(FIXTURES_DIR, "chunks.txt")
  end

  # Builds the two derived corpus files once, so that all three implementations
  # read byte-identical inputs: one sentence per line, and one "document" chunk
  # per line. Sentences are split per source line so none contains a newline.
  def prepare_corpus!
    abort "Corpus not found at #{CORPUS}. Run: bench/setup" unless File.exist?(CORPUS)
    return if [sentences_path, chunks_path].all? { File.exist?(_1) && File.mtime(_1) >= File.mtime(CORPUS) }

    load_kabosu
    lines = File.readlines(CORPUS, chomp: true, encoding: "UTF-8").map(&:strip).reject(&:empty?)
    sentences = lines.flat_map { Kabosu.split_sentences(_1) }.map(&:strip).reject(&:empty?)
    File.write(sentences_path, sentences.join("\n") << "\n")

    chunks = [+""]
    lines.each do |line|
      chunks << +"" if !chunks.last.empty? && chunks.last.bytesize + line.bytesize > CHUNK_BYTES
      chunks.last << line
    end
    File.write(chunks_path, chunks.join("\n") << "\n")
  end

  def read_lines(path)
    File.readlines(path, chomp: true, encoding: "UTF-8").reject(&:empty?)
  end

  def sentences
    prepare_corpus!
    read_lines(sentences_path)
  end

  def chunks
    prepare_corpus!
    read_lines(chunks_path)
  end

  # Input for the churn scenarios: the opening sentences of the corpus, about
  # 1000 characters, i.e. a paragraph-sized request rather than a one-liner.
  def churn_text
    sentences.each_with_object(+"") { |s, text| text.size >= 1000 ? (break text) : text << s }
  end

  # Workloads that only exist in some kabosu builds or have no SudachiPy twin.
  # Each is skipped on a build whose API lacks it.
  BATCH = Integer(ENV.fetch("BENCH_BATCH", "64"))
  READ5 = lambda do |m|
    m.surface
    m.part_of_speech
    m.reading_form
    m.normalized_form
    m.dictionary_form
  end
  EXTRA_WORKLOADS = {
    # MorphemeList#surfaces: one call instead of one per morpheme.
    "surfaces_bulk" => [->(_tok, list) { list.respond_to?(:surfaces) },
                        ->(tok, texts) { texts.each { |s| tok.tokenize(s).surfaces } }],
    # The five fields through the bulk readers.
    "bulk5" => [->(_tok, list) { %i[surfaces parts_of_speech readings normalized_forms dictionary_forms].all? { list.respond_to?(_1) } },
                lambda { |tok, texts|
                  texts.each do |s|
                    list = tok.tokenize(s)
                    list.surfaces
                    list.parts_of_speech
                    list.readings
                    list.normalized_forms
                    list.dictionary_forms
                  end
                }],
    # Tokenizer#tokenize_batch, BATCH texts per call: one GVL release per batch.
    "batch" => [->(tok, _list) { tok.respond_to?(:tokenize_batch) },
                ->(tok, texts) { texts.each_slice(BATCH) { |slice| tok.tokenize_batch(slice) } }],
    "batch_fields5" => [->(tok, _list) { tok.respond_to?(:tokenize_batch) },
                        lambda { |tok, texts|
                          texts.each_slice(BATCH) { |slice| tok.tokenize_batch(slice).each { |list| list.each(&READ5) } }
                        }]
  }.freeze

  def extra_workloads(tok)
    probe = tok.tokenize("猫")
    EXTRA_WORKLOADS.select { |_, (available, _)| available.call(tok, probe) }.transform_values(&:last)
  end

  def iterations = Integer(ENV.fetch("BENCH_ITERS", "5"))
  def warmup = Integer(ENV.fetch("BENCH_WARMUP", "2"))

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  def time
    t = now
    yield
    now - t
  end

  # Resident set size of this process in MB, via ps so that Ruby, Python and
  # Rust are all read the same way.
  def rss_mb(pid = Process.pid)
    `ps -o rss= -p #{pid}`.to_i / 1024.0
  end

  def median(values)
    sorted = values.sort
    mid = sorted.size / 2
    sorted.size.odd? ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0
  end

  def yjit?
    defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled? ? true : false
  end

  def impl_name
    yjit? ? "kabosu+yjit" : "kabosu"
  end

  def versions
    { "kabosu" => Kabosu::VERSION, "ruby" => RUBY_DESCRIPTION, "yjit" => yjit?, "lib" => lib_dir }
  end

  # Writes the result where bench/run asked for it (BENCH_OUT), or pretty-prints
  # it when the script is run by hand.
  def emit(payload)
    if ENV["BENCH_OUT"]
      File.write(ENV["BENCH_OUT"], JSON.generate(payload))
    else
      puts JSON.pretty_generate(payload)
    end
  end

  def log(msg)
    warn msg
  end
end
