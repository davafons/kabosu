require_relative "test_helper"
require "kabosu"

# PosMatchers bound to a dictionary (Dictionary#pos_matcher, PosMatcher#bind):
# the dictionary's parts of speech are decided once, and its morphemes are then
# matched by table lookup. The pattern semantics are covered, without a
# dictionary, in pos_matcher_test.rb.
class DictionaryPosMatcherTest < Minitest::Test
  include RequiresDictionary

  TEXT = "東京都の猫が静かに走って、美しい花を食べたらしい。".freeze

  def setup
    super
    @dict = Kabosu::Dictionary.new(system_dict: Kabosu::Dictionary.path)
    @morphemes = @dict.tokenizer.tokenize(TEXT).to_a
  end

  def test_agrees_with_an_unbound_matcher_on_every_part_of_speech
    patterns = [["名詞"], %w[名詞 固有名詞], ["動詞", "*", "*", "*", "*", "連用形-促音便"], [nil, "格助詞"]]

    patterns.each do |pattern|
      bound = @dict.pos_matcher(pattern)
      unbound = Kabosu::PosMatcher.new(pattern)

      assert_equal @dict.pos_list.grep(unbound), bound.to_a
      assert_equal unbound.filter(@morphemes), bound.filter(@morphemes)
    end
  end

  def test_from_a_block
    conclusive = @dict.pos_matcher { |pos| pos[5] == "終止形-一般" }

    assert_predicate conclusive, :bound?
    assert_equal %w[た らしい], conclusive.filter(@morphemes).map(&:surface)
    assert(conclusive.to_a.all? { _1[5] == "終止形-一般" })
  end

  def test_the_block_runs_once_per_part_of_speech_not_once_per_morpheme
    calls = 0
    matcher = @dict.pos_matcher do |pos|
      calls += 1
      pos[0] == "名詞"
    end
    decided = calls

    assert_equal @dict.pos_list.size, decided
    100.times { matcher.filter(@morphemes) }
    assert_equal decided, calls
  end

  def test_ids_size_and_each_describe_the_matching_parts_of_speech
    nouns = @dict.pos_matcher(["名詞"])

    assert_equal nouns.ids.size, nouns.size
    assert_equal nouns.size, nouns.length
    assert_equal(nouns.ids.map { @dict.pos_of(_1) }, nouns.to_a)
    assert_equal nouns.ids, nouns.ids.sort
    assert(nouns.each.all? { _1.first == "名詞" })
    assert_equal nouns.size, nouns.each.size
    refute_predicate nouns, :empty?
    assert_includes nouns.ids, @morphemes.first.part_of_speech_id
    assert_match(/\A#<Kabosu::PosMatcher \d+ of \d+ parts of speech>\z/, nouns.inspect)
  end

  def test_accepts_one_list_of_patterns_like_sudachipy
    splat = @dict.pos_matcher(["名詞"], ["動詞"])
    listed = @dict.pos_matcher([["名詞"], ["動詞"]])

    assert_equal splat.ids, listed.ids
  end

  def test_a_pattern_that_matches_nothing_is_an_error
    error = assert_raises(ArgumentError) { @dict.pos_matcher(["名詞"], ["めいし"]) }

    assert_match(/\["めいし"\] does not match any part of speech/, error.message)
    assert_raises(ArgumentError) { @dict.pos_matcher }
    assert_raises(ArgumentError) { @dict.pos_matcher(["名詞"]) { true } }
  end

  # ── Set operations ──

  def test_set_operations_stay_bound_and_agree_with_set_arithmetic
    nouns = @dict.pos_matcher(["名詞"])
    proper = @dict.pos_matcher(%w[名詞 固有名詞])
    verbs = @dict.pos_matcher(["動詞"])
    all = (0...@dict.pos_list.size).to_a

    { (nouns | verbs) => (nouns.ids | verbs.ids).sort,
      (nouns & proper) => proper.ids,
      (nouns - proper) => nouns.ids - proper.ids,
      nouns.difference(proper) => nouns.ids - proper.ids,
      ~nouns => all - nouns.ids,
      nouns.invert => all - nouns.ids,
      ~(nouns | verbs) => all - nouns.ids - verbs.ids,
      (nouns & verbs) => [] }.each do |matcher, ids|
      assert_predicate matcher, :bound?
      assert_same @dict, matcher.dictionary
      assert_equal ids, matcher.ids, "#{matcher.size} parts of speech matched, expected #{ids.size}"
    end
    assert_predicate nouns & verbs, :empty?
  end

  def test_complement_of_the_complement_is_the_original
    nouns = @dict.pos_matcher(["名詞"])

    assert_equal nouns.ids, (~~nouns).ids
    assert_equal @morphemes.size, nouns.filter(@morphemes).size + (~nouns).filter(@morphemes).size
  end

  def test_combining_with_an_unbound_or_foreign_matcher_gives_an_unbound_one
    nouns = @dict.pos_matcher(["名詞"])
    other = Kabosu::Dictionary.new(system_dict: Kabosu::Dictionary.path).pos_matcher(["動詞"])

    [nouns | Kabosu::PosMatcher.verbs, nouns | other].each do |mixed|
      refute_predicate mixed, :bound?
      assert_equal %w[東京都 猫 走っ 花 食べ], mixed.filter(@morphemes).map(&:surface)
      assert_raises(ArgumentError) { mixed.ids }
    end
    assert_raises(ArgumentError) { nouns | ["動詞"] }
  end

  # ── Things the dictionary did not make ──

  def test_still_matches_raw_arrays_and_morphemes_of_other_dictionaries
    nouns = @dict.pos_matcher(["名詞"])
    foreign = Kabosu::Dictionary.new(system_dict: Kabosu::Dictionary.path).tokenizer.tokenize(TEXT).to_a

    assert nouns.match?(%w[名詞 普通名詞 一般 * * *])
    assert nouns.match?(["名詞"])
    refute nouns.match?(%w[動詞 一般 * * * *])
    assert_equal nouns.filter(@morphemes).map(&:surface), nouns.filter(foreign).map(&:surface)
  end

  def test_bind_and_unbound_matchers
    unbound = Kabosu::PosMatcher.nouns
    bound = unbound.bind(@dict)

    refute_predicate unbound, :bound?
    assert_nil unbound.dictionary
    assert_predicate bound, :bound?
    assert_predicate bound, :frozen?
    assert_same bound, bound.bind(@dict)
    assert_equal @dict.pos_matcher(["名詞"]).ids, bound.ids
    assert_raises(ArgumentError) { unbound.size }
    assert_raises(ArgumentError) { unbound.each.to_a }
    assert_equal '#<Kabosu::PosMatcher ["名詞"]>', unbound.inspect
  end

  # ── Idioms ──

  def test_works_as_a_case_condition_a_block_and_a_callable
    nouns = @dict.pos_matcher(["名詞"])
    kinds = @morphemes.map do |m|
      case m
      when nouns then :noun
      else :other
      end
    end

    assert_equal 3, kinds.count(:noun)
    assert_equal %w[東京都 猫 花], @morphemes.select(&nouns).map(&:surface)
    assert nouns.call(@morphemes.first)
    assert_equal %w[東京都 猫 花], @dict.tokenizer.tokenize(TEXT).select_pos(nouns).surfaces
  end
end
