require_relative "test_helper"
require "kabosu"
require "pathname"

class DictionaryTest < Minitest::Test
  include RequiresDictionary

  def setup
    super
    @system = Kabosu::Dictionary.path
    @dict = Kabosu::Dictionary.new(system_dict: @system)
  end

  # ── Tokenizers ──

  def test_tokenizer_and_create_are_the_same_method
    assert_equal @dict.method(:tokenizer), @dict.method(:create)
    assert_instance_of Kabosu::Tokenizer, @dict.tokenizer
    assert_equal :a, @dict.tokenizer(mode: :a).mode
    assert_equal %w[東京 都], @dict.tokenizer(mode: :a).tokenize("東京都").surfaces
  end

  def test_tokenizer_rejects_unknown_keywords
    assert_raises(ArgumentError) { @dict.tokenizer(mode: :c, foo: true) }
    assert_raises(ArgumentError) { @dict.tokenizer(debug: "yes") }
  end

  # ── Paths ──

  def test_paths_may_be_pathnames
    dict = Kabosu::Dictionary.new(config: Pathname(Kabosu::Dictionary::DEFAULT_CONFIG_PATH),
                                  system_dict: Pathname(@system), user_dicts: [])

    assert_equal %w[東京都], dict.tokenizer.tokenize("東京都").surfaces
    assert_equal "東京。大阪。",
                 Kabosu.split_sentences("東京。大阪。", with_checker: true, dictionary: Pathname(@system)).join
  end

  def test_build_user_dict_accepts_pathnames
    Dir.mktmpdir do |dir|
      csv = Pathname(File.expand_path("fixtures/user_dict.csv", __dir__))
      output = Pathname(dir).join("user.dic")
      # Against the smallest dictionary: building is slow against a large one.
      system = Kabosu::DictManager.new.readable.min_by { File.size(_1[:path]) }[:path]

      assert_equal output.to_s, Kabosu.build_user_dict(csv, output: output, system_dict: Pathname(system))
      assert_predicate Kabosu::Dictionary.new(system_dict: system, user_dicts: [output])
                                         .tokenizer.tokenize("ズィーガンボルト").first, :user?
    end
  end

  def test_things_that_are_not_paths_are_rejected
    assert_raises(ArgumentError) { Kabosu::Dictionary.new(system_dict: 123) }
    assert_raises(ArgumentError) { Kabosu::Dictionary.new(system_dict: @system, user_dicts: [nil]) }
    assert_raises(ArgumentError) { Kabosu.split_sentences("東京。", with_checker: true, dictionary: :core) }
    assert_raises(ArgumentError) { Kabosu.build_user_dict(1, output: "x.dic") }
  end

  # ── Parts of speech ──

  def test_pos_of_returns_the_part_of_speech_with_that_id
    m = @dict.tokenizer.tokenize("東京都").first

    assert_same m.part_of_speech, @dict.pos_of(m.part_of_speech_id)
    assert_equal 6, @dict.pos_of(0).size
    assert_predicate @dict.pos_of(0), :frozen?
  end

  def test_pos_of_an_id_the_dictionary_does_not_have_is_nil
    assert_nil @dict.pos_of(@dict.pos_list.size)
    assert_nil @dict.pos_of(-1)
    assert_nil @dict.pos_of(1 << 40)
    assert_raises(TypeError) { @dict.pos_of("名詞") }
  end

  def test_pos_list_is_the_whole_frozen_table_in_id_order
    list = @dict.pos_list

    assert_predicate list, :frozen?
    assert_same list, @dict.pos_list
    assert_operator list.size, :>, 100
    assert_equal list.size, list.uniq.size
    list.each_with_index { |pos, id| assert_same pos, @dict.pos_of(id) }
  end

  # ── Internals stay internal ──

  def test_native_halves_are_private
    assert_raises(NoMethodError) { Kabosu::Dictionary._new(nil, @system, nil) }
    assert_raises(NoMethodError) { @dict._tokenizer(:c, nil, false) }
    assert_raises(NoMethodError) { @dict._lookup("東京") }
    assert_raises(NoMethodError) { @dict.tokenizer._tokenize("東京") }
    assert_raises(NoMethodError) { @dict.tokenizer.tokenize("東京").first._split(:a, true) }
    assert_raises(NoMethodError) { Kabosu._split_sentences("東京。", nil, nil) }
    assert_raises(NameError) { Kabosu::NativeMorphemeList }
  end
end
