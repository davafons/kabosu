require_relative "test_helper"
require "kabosu"

class MorphemeTest < Minitest::Test
  include RequiresDictionary

  STRING_READERS = %i[surface dictionary_form normalized_form reading_form user_data to_s].freeze

  def setup
    super
    @dict = Kabosu::Dictionary.new(system_dict: Kabosu::Dictionary.path)
    @tok = @dict.create
  end

  # ── Strings ──

  def test_every_string_accessor_returns_a_frozen_string
    morphemes = @tok.tokenize("東京都に住んでいた").to_a +
                [@dict.oov_morpheme(0, "ズィーガン"), @dict.lookup("東京都").first, @dict.entries.first]

    morphemes.each do |m|
      STRING_READERS.each do |reader|
        value = m.public_send(reader)
        assert_predicate value, :frozen?, "#{reader} returned a mutable String for #{m.inspect}"
        assert_equal Encoding::UTF_8, value.encoding
      end
    end
  end

  def test_to_s_is_the_surface
    m = @tok.tokenize("東京都").first

    assert_equal "東京都", m.to_s
    assert_equal "東京都に", @tok.tokenize("東京都に").map { "#{_1}" }.join # rubocop:disable Style/RedundantInterpolation
  end

  def test_inspect_escapes_like_a_string_literal
    m = @dict.oov_morpheme(0, %(say "hi"\n))

    assert_includes m.inspect, 'surface="say \"hi\"\n"'
    assert_match(/\A#<Kabosu::Morpheme surface="東京都" pos_id=\d+ reading="トウキョウト" 0\.\.3>\z/,
                 @tok.tokenize("東京都").first.inspect)
  end

  # ── Offsets ──

  TEXT = "ｶﾎﾞｽは😀東京都のﾃﾞｼﾞﾀﾙ果物です".freeze

  def test_char_range_and_byte_range_slice_the_surface_out_of_the_text
    @tok.tokenize(TEXT).each do |m|
      assert_equal m.surface, TEXT[m.char_range]
      assert_equal m.surface, TEXT.byteslice(m.byte_range)
      assert_equal m.begin_c...m.end_c, m.char_range
      assert_equal m.begin...m.end, m.byte_range
    end
  end

  def test_length_is_in_characters
    @tok.tokenize(TEXT).each do |m|
      assert_equal m.surface.size, m.length
      assert_equal m.length, m.size
    end
    assert_equal 5, @dict.oov_morpheme(0, "ズィーガン").length
    assert_equal 2, @tok.tokenize("附属").first.normalized_form_morpheme.length
  end

  # SudachiPy's name for the surface before any projection; kabosu has no
  # projections, so it is the surface.
  def test_raw_surface_is_the_surface
    @tok.tokenize(TEXT).each { assert_same _1.surface, _1.raw_surface }
  end

  # ── Hashes and pattern matching ──

  def test_to_h
    hash = @tok.tokenize("東京都").first.to_h

    assert_equal Kabosu::Morpheme::FIELDS.map { _1.to_s.delete_suffix("?").to_sym }, hash.keys
    assert_equal ["東京都", "トウキョウト", false, 0...3],
                 [hash[:surface], hash[:reading_form], hash[:oov], hash[:begin_c]...hash[:end_c]].flatten
    assert_equal "名詞", hash[:part_of_speech].first
  end

  def test_pattern_matching
    matched = @tok.tokenize("東京都に住んでいる").filter_map do |m|
      case m
      in { part_of_speech: ["動詞", *], dictionary_form: } then [:verb, dictionary_form]
      in { part_of_speech: ["名詞", "固有名詞", *], surface:, oov: false } then [:name, surface]
      else nil
      end
    end

    assert_equal [[:name, "東京都"], [:verb, "住む"], [:verb, "いる"]], matched
    assert_equal({ surface: "東京都" }, @tok.tokenize("東京都").first.deconstruct_keys([:surface]))
  end

  # ── Equality ──

  def test_morphemes_are_equal_by_value
    text = "東京都に住んでいる"
    list = @tok.tokenize(text)
    again = @tok.tokenize(text)
    grouped = list.group_morphemes.flatten

    assert_equal list.to_a, grouped
    assert_equal list.to_a, again.to_a
    assert_equal list.map(&:hash), again.map(&:hash)
    assert list[0].eql?(again[0])
    assert_equal 5, (list.to_a + again.to_a + grouped).uniq.size
    assert_equal 0, { list[0] => 0 }[again[0]]
  end

  def test_morphemes_that_differ_are_not_equal
    list = @tok.tokenize("猫と猫")
    other = Kabosu::Dictionary.new(system_dict: Kabosu::Dictionary.path).tokenizer.tokenize("猫と猫")

    refute_equal list[0], list[2], "the same word at another offset"
    refute_equal list[0], list[1]
    refute_equal list[0], other[0], "the same word of another dictionary"
    refute_equal list[0], "猫"
    refute_equal list[0], nil
  end

  # ── Lifetimes ──

  def test_morphemes_outlive_their_list_tokenizer_and_dictionary
    morphemes = Kabosu::Dictionary.new(system_dict: Kabosu::Dictionary.path)
                                  .create.tokenize("東京都に住んでいる").to_a
    parts = morphemes.first.split(mode: :a).to_a
    lemma = morphemes[2].dictionary_form_morpheme

    3.times { GC.start(full_mark: true, immediate_sweep: true) }
    GC.compact if GC.respond_to?(:compact)

    assert_equal %w[東京都 に 住ん で いる], morphemes.map(&:surface)
    assert_equal %w[東京 都], parts.map(&:surface)
    assert_equal "住む", lemma.surface
    assert_equal "動詞", lemma.part_of_speech.first
    assert_equal %w[住ん で], morphemes[2].split(mode: :a, add_single: true).map(&:surface) + [morphemes[3].surface]
  end

  # ── Split ──

  def test_split_of_an_unsplittable_morpheme
    m = @tok.tokenize("猫").first

    assert_empty m.split(mode: :a)
    assert_empty m.split(mode: :c)
    assert_equal ["猫"], m.split(mode: :a, add_single: true).map(&:surface)
    same = m.split(mode: :a, add_single: true).first
    assert_equal [m.begin, m.end, m.word_id], [same.begin, same.end, same.word_id]
    assert_equal ["猫"], m.split(mode: :c, add_single: true).map(&:surface)
  end

  def test_split_parts_can_be_split_again
    tok = @dict.create
    parts = tok.tokenize("東京都に住んでいる").flat_map { _1.split(mode: :b, add_single: true).to_a }
    finer = parts.flat_map { _1.split(mode: :a, add_single: true).to_a }

    assert_equal @dict.create(mode: :a).tokenize("東京都に住んでいる").surfaces, finer.map(&:surface)
  end

  def test_split_of_a_dictionary_entry
    entry = @dict.lookup_all_entries("東京都").first
    parts = entry.split(mode: :a)

    assert_kind_of Kabosu::MorphemeList, parts
    assert_equal %w[東京 都], parts.map(&:surface)
    assert_equal([[0, 6], [6, 9]], parts.map { [_1.begin, _1.end] })
    assert_empty entry.split(mode: :c)
  end

  # ── Lookup ──

  # Used to re-normalize every prefix of the query, which made it quadratic:
  # 16,000 characters took over four seconds. It is one pass now. Compared as
  # a ratio of CPU times so that a slow or busy machine cannot fail it: eight
  # times the text costs about 8 times as much when linear, 64 when quadratic.
  def test_lookup_is_linear_in_the_query
    sentence = "東京都に住んでいる"
    short = sentence * 222
    long = sentence * 1776 # just under the 49,149-byte limit
    # Repeated until 50 ms of CPU time has gone by: one short lookup is far
    # below the resolution of the CPU clock on some platforms (15 ms on
    # Windows).
    cpu_time = lambda do |query|
      clock = -> { Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) }
      started = clock.call
      lookups = 0
      loop do
        @dict.lookup(query)
        lookups += 1
        spent = clock.call - started
        break spent / lookups if spent >= 0.05
      end
    end

    assert_equal @dict.lookup(sentence).map(&:surface), @dict.lookup(long).map(&:surface)
    ratio = cpu_time.call(long) / cpu_time.call(short)

    assert_operator ratio, :<, 24, "8 times the query took #{ratio.round(1)} times the CPU time"
  end

  def test_lookup_maps_hits_back_onto_the_original_text
    found = @dict.lookup("ｺﾝﾋﾟｭｰﾀｰｳｲﾙｽ")

    assert_includes found.map(&:surface), "ｺﾝﾋﾟｭｰﾀｰ"
    found.each do |m|
      assert_equal [0, 0], [m.begin, m.begin_c]
      assert_equal [m.surface.bytesize, m.surface.size], [m.end, m.end_c]
      assert "ｺﾝﾋﾟｭｰﾀｰｳｲﾙｽ".start_with?(m.surface)
    end
  end

  def test_lookup_of_nothing_is_empty
    assert_empty @dict.lookup("")
    assert_empty @dict.lookup("\u{E000}") # private use: in no dictionary
  end
end
