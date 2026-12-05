require "digest"
require "json"

# Builds, from kabosu, the same records test/parity/dump_features.py builds
# from SudachiPy. Keep the two in step.
module ParityRecords
  CASES_PATH = File.expand_path("cases.json", __dir__)
  USER_CSV = File.expand_path("user_dict.csv", __dir__)

  # Results whose canonical form is longer than this many characters are
  # compared as a count and a digest instead of verbatim.
  DIGEST_OVER = 4000

  RECORD_FIELDS = %w[surface begin end length word_id dictionary_id oov part_of_speech_id part_of_speech
                     dictionary_form normalized_form reading_form synonym_group_ids user_data].freeze

  module_function

  def cases
    @cases ||= JSON.parse(File.read(CASES_PATH))
  end

  def expand(text)
    text.is_a?(String) ? text : (text["repeat"] * text["times"]) + text["suffix"]
  end

  def record(morpheme)
    [morpheme.surface,
     morpheme.begin_c, # SudachiPy offsets are in characters
     morpheme.end_c,
     morpheme.length,
     morpheme.word_id,
     morpheme.dictionary_id,
     morpheme.oov?,
     morpheme.part_of_speech_id,
     morpheme.part_of_speech,
     morpheme.dictionary_form,
     morpheme.normalized_form,
     morpheme.reading_form,
     morpheme.synonym_group_ids,
     morpheme.user_data]
  end

  def span(morpheme)
    [morpheme.surface, morpheme.begin_c, morpheme.end_c, morpheme.word_id]
  end

  # A dictionary hit, minus the offsets and surface (see dump_features.py).
  def entry(morpheme)
    record(morpheme).drop(4)
  end

  def canonical(value)
    value.is_a?(Array) ? value.map { canonical(_1) }.join(",") : value.to_s
  end

  def compact(records)
    text = records.map { |record| record.map { canonical(_1) }.join("\x1f") }.join("\n")
    return { "records" => records } if text.size <= DIGEST_OVER

    { "count" => records.size, "sha256" => Digest::SHA256.hexdigest(text) }
  end
end

# Loads the committed SudachiPy fixtures, or says why they cannot be used.
module ParityFixtures
  DIR = File.expand_path("fixtures", __dir__)
  REGENERATE = "test/parity/setup.sh && ruby -Ilib test/parity/generate.rb".freeze

  module_function

  def meta
    path = File.join(DIR, "meta.json")
    File.exist?(path) ? JSON.parse(File.read(path)) : nil
  end

  # The installed dictionary the fixtures were generated with, or a reason to
  # skip: [entry, nil] or [nil, reason].
  def dictionary
    return [nil, "No SudachiPy fixtures. Run: #{REGENERATE}"] unless meta

    entry = Kabosu::Dictionary.list.find { _1[:edition] == meta["dict_edition"] }
    return [nil, "Parity dict edition '#{meta["dict_edition"]}' not installed"] unless entry

    if entry[:version] != meta["dict_version"]
      return [nil, "Dictionary drift: fixtures=#{meta["dict_version"]} installed=#{entry[:version]}; " \
                   "regenerate fixtures"]
    end
    [entry, nil]
  end

  def features
    @features ||= JSON.parse(File.read(File.join(DIR, "features.json")))
  end

  # Whether the feature fixtures were generated from the inputs as they are now.
  def features_current?
    meta["cases_sha256"] == Digest::SHA256.file(ParityRecords::CASES_PATH).hexdigest &&
      meta["user_dict_sha256"] == Digest::SHA256.file(ParityRecords::USER_CSV).hexdigest
  end
end
