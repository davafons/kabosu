require_relative "test_helper"
require "kabosu/morpheme_list"

class MorphemeListTest < Minitest::Test
  def setup
    @morphemes = [
      MockMorpheme.new(surface: "東京", reading_form: "トウキョウ",
                       dictionary_form: "東京", normalized_form: "東京",
                       part_of_speech: %w[名詞 固有名詞 地名 一般 * *], oov?: false),
      MockMorpheme.new(surface: "都", reading_form: "ト",
                       dictionary_form: "都", normalized_form: "都",
                       part_of_speech: %w[名詞 普通名詞 一般 * * *], oov?: false),
      MockMorpheme.new(surface: "に", reading_form: "ニ",
                       dictionary_form: "に", normalized_form: "に",
                       part_of_speech: %w[助詞 格助詞 * * * *], oov?: false)
    ]
    @list = Kabosu::MorphemeList.new(@morphemes)
  end

  # ── Enumerable ──

  def test_each_yields_morphemes
    yielded = []
    # Deliberately exercises #each (the method under test), not #map.
    @list.each { yielded << _1 } # rubocop:disable Style/MapIntoArray
    assert_equal @morphemes, yielded
  end

  def test_is_enumerable
    assert_kind_of Enumerable, @list
  end

  def test_map
    assert_equal %w[東京 都 に], @list.map(&:surface)
  end

  def test_select
    nouns = @list.select { _1.part_of_speech.first == "名詞" }
    assert_equal 2, nouns.size
  end

  def test_any
    assert(@list.any? { _1.surface == "東京" })
    refute(@list.any? { _1.surface == "大阪" })
  end

  def test_none
    assert @list.none?(&:oov?)
  end

  # ── Accessors ──

  def test_size
    assert_equal 3, @list.size
  end

  def test_bracket_access
    assert_equal "東京", @list[0].surface
    assert_equal "都", @list[1].surface
  end

  def test_bracket_access_negative_index
    assert_equal "に", @list[-1].surface
  end

  def test_bracket_access_out_of_range_is_nil
    assert_nil @list[3]
    assert_nil @list[-4]
    assert_nil Kabosu::MorphemeList.new([])[0]
  end

  def test_bracket_access_with_ranges_and_lengths_matches_array
    [[0, 2], [1, 5], [3, 1], [4, 1], [-2, 2], [0, 0]].each do |start, length|
      assert_same_slice @morphemes[start, length], @list[start, length], "list[#{start}, #{length}]"
    end
    [0..1, 1.., ..-2, 0...0, 5..6, -2..].each do |range|
      assert_same_slice @morphemes[range], @list[range], "list[#{range}]"
    end
    assert_equal @morphemes.slice(1, 2), @list.slice(1, 2)
  end

  def test_first_and_last
    assert_equal @morphemes.first, @list.first
    assert_equal @morphemes.last, @list.last
    assert_equal @morphemes.first(2), @list.first(2)
    assert_equal @morphemes.last(2), @list.last(2)
    assert_equal @morphemes, @list.first(10)
    assert_equal @morphemes, @list.last(10)
    assert_empty @list.first(0)
    assert_raises(ArgumentError) { @list.first(-1) }
    assert_raises(ArgumentError) { @list.last(-1) }
    assert_nil Kabosu::MorphemeList.new([]).first
    assert_nil Kabosu::MorphemeList.new([]).last
  end

  def test_length_and_empty
    assert_equal 3, @list.length
    assert_equal 3, @list.count
    refute_empty @list
    assert_empty Kabosu::MorphemeList.new([])
  end

  def test_each_returns_self_with_a_block_and_a_sized_enumerator_without
    assert_same(@list, @list.each { nil })

    enum = @list.each
    assert_kind_of Enumerator, enum
    assert_equal 3, enum.size
    assert_equal @morphemes, enum.to_a
  end

  def test_to_a_is_a_fresh_array
    array = @list.to_a
    array.clear

    assert_equal @morphemes, @list.to_a
  end

  def test_internal_cost_is_read_only
    assert_nil @list.internal_cost
    assert_equal 42, Kabosu::MorphemeList.new(@morphemes, internal_cost: 42).internal_cost
    refute_respond_to @list, :internal_cost=
  end

  # ── Convenience methods ──

  def test_to_s_separates_surfaces_with_spaces
    assert_equal "東京 都 に", @list.to_s
    assert_equal "東京 都 に", "#{@list}" # rubocop:disable Style/RedundantInterpolation
    assert_equal "", Kabosu::MorphemeList.new([]).to_s
  end

  def test_to_text_joins_surfaces
    assert_equal "東京都に", @list.to_text
  end

  def test_surfaces
    assert_equal %w[東京 都 に], @list.surfaces
  end

  def test_readings
    assert_equal %w[トウキョウ ト ニ], @list.readings
  end

  def test_dictionary_forms
    assert_equal %w[東京 都 に], @list.dictionary_forms
  end

  # ── inspect ──

  def test_inspect_includes_size
    assert_match(/3 morphemes/, @list.inspect)
  end

  def test_inspect_includes_surfaces
    assert_match(/東京/, @list.inspect)
  end

  # ── group_morphemes delegation + fallback ──

  def test_group_morphemes_delegates_to_source_when_available
    # The mock intentionally defines a `size` member mirroring the lazy source.
    # rubocop:disable Lint/StructNewOverride
    source = Struct.new(:morpheme_at, :morphemes, :size, :surfaces, :group_morphemes, :internal_cost)
                   .new(nil, [], 0, [], [["from_source"]], nil)
    # rubocop:enable Lint/StructNewOverride

    list = Kabosu::MorphemeList.new(source)
    result = list.group_morphemes
    assert_equal [["from_source"]], result
  end

  def test_group_morphemes_fallback_te_form_absorbed
    # When no lazy source is present the Ruby fallback must produce the
    # same jpdb-style grouping as the Rust path for the canonical te-form
    # case: て/で + いる/ある/くる/etc. collapses into one group.
    morphemes = [
      MockMorpheme.new(surface: "住ん", reading_form: "スン",
                       dictionary_form: "住む", normalized_form: "住ん",
                       part_of_speech: %w[動詞 一般 * * * 連用形], oov?: false),
      MockMorpheme.new(surface: "で", reading_form: "デ",
                       dictionary_form: "で", normalized_form: "で",
                       part_of_speech: %w[助詞 接続助詞 * * * *], oov?: false),
      MockMorpheme.new(surface: "いる", reading_form: "イル",
                       dictionary_form: "いる", normalized_form: "いる",
                       part_of_speech: %w[動詞 非自立可能 * * * 連用形], oov?: false)
    ]
    list = Kabosu::MorphemeList.new(morphemes)
    grouped = list.group_morphemes
    surfaces = grouped.map { |g| g.map(&:surface).join }
    assert_equal ["住んでいる"], surfaces
  end

  def test_group_morphemes_fallback_clause_boundary_not_absorbed
    # The Ruby fallback must NOT merge clause-boundary particles into the
    # preceding group, otherwise two clauses would be presented as one chip.
    morphemes = [
      MockMorpheme.new(surface: "食べ", reading_form: "タベ",
                       dictionary_form: "食べる", normalized_form: "食べ",
                       part_of_speech: %w[動詞 一般 * * * 連用形], oov?: false),
      MockMorpheme.new(surface: "ながら", reading_form: "ナガラ",
                       dictionary_form: "ながら", normalized_form: "ながら",
                       part_of_speech: %w[助詞 接続助詞 * * * *], oov?: false),
      MockMorpheme.new(surface: "働く", reading_form: "ハタラク",
                       dictionary_form: "働く", normalized_form: "働く",
                       part_of_speech: %w[動詞 一般 * * * 終止形], oov?: false)
    ]
    list = Kabosu::MorphemeList.new(morphemes)
    grouped = list.group_morphemes
    surfaces = grouped.map { |g| g.map(&:surface).join }
    assert_equal 3, surfaces.size
    assert_includes surfaces, "ながら"
    assert_includes surfaces, "働く"
  end

  private

  # Array answers nil for a slice that starts past its end, and so must the
  # list: assert_equal is not for nil.
  def assert_same_slice(expected, actual, message)
    if expected.nil?
      assert_nil actual, message
    else
      assert_equal expected, actual, message
    end
  end
end
