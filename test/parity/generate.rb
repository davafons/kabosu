# Regenerates the SudachiPy parity fixtures by running the official Python
# bindings, pointed at the same dictionary, config, and resources kabosu uses:
#
# * dump_sudachipy.py over the shared corpus in all three split modes
#   (sudachipy_{A,B,C}.jsonl), and
# * dump_features.py over test/parity/cases.json (features.json): edge-case
#   inputs, split, lookups, normalization, OOV morphemes, field subsets, POS
#   matchers and a user dictionary built here from test/parity/user_dict.csv.
#
# Requires the venv created by test/parity/setup.sh.
#
#   ruby -Ilib test/parity/generate.rb
#
# Commit the regenerated fixtures so `rake test` can run the comparison without
# a Python toolchain.

require "json"
require "fileutils"
require "tmpdir"
require "digest"
require "kabosu"
require_relative "../conformance/corpus_helper"
require_relative "records"

DIR = __dir__
VENV_PYTHON = File.join(DIR, "venv", "bin", "python")
DUMP_SCRIPT = File.join(DIR, "dump_sudachipy.py")
FEATURES_SCRIPT = File.join(DIR, "dump_features.py")
FIXTURES_DIR = File.join(DIR, "fixtures")
RESOURCE_DIR = File.expand_path("../../lib/kabosu/resources", DIR)
CONFIG_PATH = File.join(RESOURCE_DIR, "sudachi.json")
MODES = %w[A B C].freeze
EDITION = ENV.fetch("KABOSU_DICT_EDITION", "core")

abort "SudachiPy venv missing. Run: test/parity/setup.sh" unless File.executable?(VENV_PYTHON)

entry = Kabosu::Dictionary.list.find { _1[:edition] == EDITION }
abort "No '#{EDITION}' dictionary installed. Run: rake kabosu:install[#{EDITION}]" unless entry

sudachipy_version = IO.popen([VENV_PYTHON, "-c", "import sudachipy; print(sudachipy.__version__)"], &:read).strip

FileUtils.mkdir_p(FIXTURES_DIR)

MODES.each do |mode|
  cmd = [VENV_PYTHON, DUMP_SCRIPT, ConformanceCorpus::PATH, entry[:path], RESOURCE_DIR, CONFIG_PATH, mode]
  output = IO.popen(cmd, &:read)
  abort "dump_sudachipy.py failed for mode #{mode}" unless $?.success?
  path = File.join(FIXTURES_DIR, "sudachipy_#{mode}.jsonl")
  File.write(path, output)
  puts "wrote #{File.basename(path)} (#{output.count("\n")} morphemes)"
end

Dir.mktmpdir do |dir|
  user_dic = Kabosu.build_user_dict(ParityRecords::USER_CSV, output: File.join(dir, "user.dic"),
                                                             system_dict: entry[:path])
  cmd = [VENV_PYTHON, FEATURES_SCRIPT, ParityRecords::CASES_PATH, entry[:path], RESOURCE_DIR, CONFIG_PATH, user_dic]
  output = IO.popen(cmd, &:read)
  abort "dump_features.py failed" unless $?.success?
  File.write(File.join(FIXTURES_DIR, "features.json"), output)
  puts "wrote features.json (#{output.bytesize} bytes)"
end

meta = {
  "sudachipy_version" => sudachipy_version,
  "dict_edition" => EDITION,
  "dict_version" => entry[:version],
  "corpus_sha256" => ConformanceCorpus.sha256,
  "cases_sha256" => Digest::SHA256.file(ParityRecords::CASES_PATH).hexdigest,
  "user_dict_sha256" => Digest::SHA256.file(ParityRecords::USER_CSV).hexdigest,
  "modes" => MODES
}
File.write(File.join(FIXTURES_DIR, "meta.json"), "#{JSON.pretty_generate(meta)}\n")
puts "wrote meta.json: #{meta.slice("sudachipy_version", "dict_edition", "dict_version")}"
