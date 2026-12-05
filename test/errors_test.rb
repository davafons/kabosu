require_relative "test_helper"
require "kabosu"
require "json"

# Native failures arrive as the right Kabosu error class straight from the
# extension. Nothing is classified by matching on the message, so a path that
# happens to contain "config" or "json" cannot change the class.
class ErrorsTest < Minitest::Test
  include RequiresDictionary

  V0_HEADER = ["344439921a019fce"].pack("H*")

  def setup
    super
    @system = Kabosu::Dictionary.path
    @dict = Kabosu::Dictionary.new(system_dict: @system)
    @tok = @dict.create
  end

  # An absolute path that does not exist, on every platform: on Windows
  # "/nonexistent" is drive-relative, which upstream reports as a config error.
  def missing(name)
    File.expand_path(name, "/nonexistent")
  end

  def test_error_hierarchy
    assert_equal StandardError, Kabosu::Error.superclass
    [Kabosu::ConfigError, Kabosu::DictionaryError, Kabosu::LookupError,
     Kabosu::TokenizationError, Kabosu::SentenceSplitError].each do |klass|
      assert_equal Kabosu::Error, klass.superclass
    end
  end

  # ── Dictionary.new ──

  def test_a_missing_config_file_is_a_config_error
    error = assert_raises(Kabosu::ConfigError) { Kabosu::Dictionary.new(config: missing("sudachi.json")) }
    assert_match(%r{/nonexistent/sudachi\.json}, error.message)
  end

  def test_an_unparsable_config_file_is_a_config_error
    Dir.mktmpdir do |dir|
      config = File.join(dir, "broken.json")
      File.write(config, "{ not json")

      assert_raises(Kabosu::ConfigError) { Kabosu::Dictionary.new(config: config, system_dict: @system) }
    end
  end

  def test_a_config_that_names_a_missing_dictionary_is_a_config_error
    Dir.mktmpdir do |dir|
      config = File.join(dir, "sudachi.json")
      File.write(config, JSON.generate(JSON.parse(File.read(Kabosu::Dictionary::DEFAULT_CONFIG_PATH))
                                           .merge("systemDict" => missing("system.dic"))))

      assert_raises(Kabosu::ConfigError) { Kabosu::Dictionary.new(config: config) }
    end
  end

  def test_a_missing_system_dictionary_is_a_dictionary_error
    assert_raises(Kabosu::DictionaryError) { Kabosu::Dictionary.new(system_dict: missing("system.dic")) }
  end

  # These paths used to be classified as ConfigError because the message
  # mentioned "config" or "json".
  def test_the_class_does_not_depend_on_what_the_path_looks_like
    %w[/home/someone/.config/kabosu/system.dic /tmp/setting.json/system.dic /srv/json/system.dic].each do |unix_path|
      path = File.expand_path(unix_path)
      assert_raises(Kabosu::DictionaryError, path) { Kabosu::Dictionary.new(system_dict: path) }
    end
  end

  def test_a_file_that_is_not_a_dictionary_is_a_dictionary_error
    Dir.mktmpdir do |dir|
      junk = File.join(dir, "config.json.dic")
      File.binwrite(junk, "definitely not a dictionary" * 100)

      assert_raises(Kabosu::DictionaryError) { Kabosu::Dictionary.new(system_dict: junk) }
    end
  end

  def test_a_pre_v1_dictionary_says_how_to_fix_it
    Dir.mktmpdir do |dir|
      old = File.join(dir, "system_core.dic")
      File.binwrite(old, V0_HEADER + ("\0" * 4096))

      error = assert_raises(Kabosu::DictionaryError) { Kabosu::Dictionary.new(system_dict: old) }
      assert_match(/V0 version/, error.message)
      assert_match(/rake kabosu:install/, error.message)
    end
  end

  def test_a_missing_user_dictionary_is_a_dictionary_error
    assert_raises(Kabosu::DictionaryError) do
      Kabosu::Dictionary.new(system_dict: @system, user_dicts: [missing("user.dic")])
    end
  end

  # The config names the system dictionary here, but the path that fails was
  # passed in: that is not the config's fault.
  def test_a_bad_user_dictionary_next_to_a_config_provided_system_dictionary_is_a_dictionary_error
    Dir.mktmpdir do |dir|
      config = File.join(dir, "sudachi.json")
      File.write(config, JSON.generate(JSON.parse(File.read(Kabosu::Dictionary::DEFAULT_CONFIG_PATH))
                                           .merge("systemDict" => @system)))
      not_a_dictionary = File.join(dir, "user.dic")
      File.write(not_a_dictionary, "not a dictionary")

      [missing("user.dic"), not_a_dictionary].each do |user_dict|
        assert_raises(Kabosu::DictionaryError, user_dict) do
          Kabosu::Dictionary.new(config: config, user_dicts: [user_dict])
        end
      end
      assert_equal %w[東京都], Kabosu::Dictionary.new(config: config).tokenizer.tokenize("東京都").surfaces
    end
  end

  # ...and when the config's own dictionary is the broken one, it still is.
  def test_a_config_with_a_missing_dictionary_is_a_config_error_whatever_else_is_passed
    Dir.mktmpdir do |dir|
      config = File.join(dir, "sudachi.json")
      File.write(config, JSON.generate(JSON.parse(File.read(Kabosu::Dictionary::DEFAULT_CONFIG_PATH))
                                           .merge("systemDict" => missing("system.dic"))))

      assert_raises(Kabosu::ConfigError) do
        Kabosu::Dictionary.new(config: config, user_dicts: [missing("user.dic")])
      end
    end
  end

  # ── Out-of-range integers ──

  def test_integers_too_large_for_native_code_are_not_range_errors
    dict = Kabosu::Dictionary.new(system_dict: @system)

    assert_nil dict.pos_of(10**30)
    assert_nil dict.pos_of(-(10**30))
    [1.5, "1", nil].each { |id| assert_raises(TypeError, id.inspect) { dict.pos_of(id) } }
    assert_raises(ArgumentError) { dict.oov_morpheme(10**30, "かぼす") }
    assert_raises(ArgumentError) { dict.oov_morpheme(-1, "かぼす") }
    assert_equal %w[東京。 大阪。], Kabosu.split_sentences("東京。大阪。", limit: 2**70)
    assert_nil dict.lookup("東京")[10**30]
  end

  # ── Tokenizing ──

  # sudachi.rs indexes its input with 16-bit offsets: 49,149 bytes at most.
  def test_input_over_the_upstream_limit_is_a_tokenization_error
    limit = 49_149
    assert_equal limit / 3, @tok.tokenize("あ" * (limit / 3)).map(&:surface).join.size

    error = assert_raises(Kabosu::TokenizationError) { @tok.tokenize("あ" * ((limit / 3) + 1)) }
    assert_match(/too long.*49149/, error.message)
  end

  def test_the_tokenizer_still_works_after_an_error
    assert_raises(Kabosu::TokenizationError) { @tok.tokenize("a" * 50_000) }

    assert_equal %w[東京 都], @dict.create(mode: :a).tokenize("東京都").surfaces
    assert_equal %w[東京都], @tok.tokenize("東京都").surfaces
  end

  def test_invalid_utf8_is_an_encoding_error
    assert_raises(EncodingError) { @tok.tokenize("東京\xFF都") }
    assert_raises(EncodingError) { @tok.tokenize("\xE6\x9D".dup.force_encoding("UTF-8")) }
    assert_raises(EncodingError) { @dict.lookup("東京\xFF都") }
    assert_raises(EncodingError) { @dict.normalize("東京\xFF都") }
    assert_raises(EncodingError) { Kabosu.split_sentences("東京\xFF都。") }
  end

  def test_binary_strings_are_rejected_rather_than_guessed_at
    assert_raises(EncodingError) { @tok.tokenize("東京都".b) }
  end

  def test_other_encodings_are_transcoded
    %w[UTF-16LE EUC-JP Shift_JIS Windows-31J].each do |encoding|
      list = @tok.tokenize("東京都に住む".encode(encoding))

      assert_equal %w[東京都 に 住む], list.surfaces, encoding
      assert_equal [Encoding::UTF_8], list.surfaces.map(&:encoding).uniq
      assert_equal [0, 9], [list.first.begin, list.first.end], "offsets are into the UTF-8 text"
    end
    assert_equal %w[東京都], @dict.lookup("東京都".encode("Shift_JIS")).surfaces.last(1)
  end

  def test_bytes_that_are_invalid_in_their_own_encoding_are_an_encoding_error
    broken_sjis = "\x93\x8C\x8B\x9E\xFF".dup.force_encoding("Shift_JIS")

    assert_raises(EncodingError) { @tok.tokenize(broken_sjis) }
    assert_raises(EncodingError) { @tok.tokenize_batch(["東京", broken_sjis]) }
  end

  # ── Other entry points ──

  def test_lookup_over_the_limit_is_a_lookup_error
    assert_raises(Kabosu::LookupError) { @dict.lookup("あ" * 20_000) }
    assert_raises(Kabosu::LookupError) { @dict.lookup_all_entries("あ" * 20_000) }
  end

  def test_normalize_over_the_limit_is_a_kabosu_error
    assert_raises(Kabosu::Error) { @dict.normalize("あ" * 20_000) }
  end

  def test_split_sentences_with_a_bad_checker_dictionary_is_a_sentence_split_error
    assert_raises(Kabosu::SentenceSplitError) do
      Kabosu.split_sentences("東京。", with_checker: true, dictionary: missing("system.dic"))
    end
  end

  def test_build_user_dict_failures_are_dictionary_errors
    Dir.mktmpdir do |dir|
      output = File.join(dir, "out.dic")
      csv = File.expand_path("fixtures/user_dict.csv", __dir__)

      assert_raises(Kabosu::DictionaryError) do
        Kabosu.build_user_dict(missing("words.csv"), output: output, system_dict: @system)
      end
      assert_raises(Kabosu::DictionaryError) do
        Kabosu.build_user_dict(csv, output: output, system_dict: missing("system.dic"))
      end
    end
  end

  def test_oov_morpheme_rejects_ids_the_dictionary_does_not_have
    [-1, 65_000, 1 << 20, 1 << 40].each do |pos_id|
      error = assert_raises(ArgumentError) { @dict.oov_morpheme(pos_id, "x") }
      assert_match(/invalid part-of-speech id #{pos_id}/, error.message)
    end
  end
end
