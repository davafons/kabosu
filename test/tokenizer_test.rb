require_relative "test_helper"
require "kabosu"
require "set"

class TokenizerTest < Minitest::Test
  include RequiresDictionary

  def setup
    super
    @dict = Kabosu::Dictionary.new(system_dict: Kabosu::Dictionary.path)
    @tok_c = @dict.create(mode: :c)
    @tok_a = @dict.create(mode: :a)
  end

  # ── Creation ──

  def test_create_returns_tokenizer
    assert_instance_of Kabosu::Tokenizer, @tok_c
  end

  # ── tokenize returns MorphemeList ──

  def test_tokenize_returns_morpheme_list
    assert_instance_of Kabosu::MorphemeList, @tok_c.tokenize("東京")
  end

  # Records what a MorphemeList asks of the native result behind it.
  class SpiedResult
    attr_reader :asked

    def initialize(native)
      @native = native
      @asked = []
    end

    %i[size internal_cost surfaces group_morphemes morphemes].each do |name|
      define_method(name) do
        @asked << name
        @native.public_send(name)
      end
    end

    def morpheme_at(index)
      @asked << [:morpheme_at, index]
      @native.morpheme_at(index)
    end
  end

  def test_tokenize_morpheme_list_is_lazy
    result = SpiedResult.new(@tok_c.tokenize("東京都に住んでいる").instance_variable_get(:@native))
    list = Kabosu::MorphemeList.new(result)
    made = -> { result.asked.grep_v(Symbol) + result.asked.grep(:morphemes) }

    list.surfaces
    list.size
    list.to_text
    list.inspect
    assert_empty made.call, "the bulk readers should not make Morpheme objects"

    first = list[0]
    assert_instance_of Kabosu::Morpheme, first
    assert_same first, list[0], "expected morphemes to be memoized per index"
    assert_same first, list.first
    assert_equal [[:morpheme_at, 0]], made.call, "asking for one morpheme should make exactly one"

    # Iterating makes the rest in one call, and keeps the one already handed out.
    assert_same first, list.to_a.first
    assert_same first, list.each.next
    assert_same list.to_a[3], list[3]
    assert_same list.to_a.last, list.map { _1 }.last
    assert_equal [[:morpheme_at, 0], :morphemes], made.call
  end

  def test_tokenize_rejects_non_string_input
    assert_raises(ArgumentError) { @tok_c.tokenize(123) }
  end

  # ── tokenize_batch ──

  def test_tokenize_batch_gives_the_same_lists_as_tokenizing_one_by_one
    texts = ["東京都に住んでいる", "", "大阪も好きだ", "吾輩は猫である。" * 400, "食べました"]
    fields = %i[surface part_of_speech reading_form begin end total_cost word_id]
    snapshot = ->(list) { [list.internal_cost, list.map { |m| fields.map { m.public_send(_1) } }] }

    batch = @tok_c.tokenize_batch(texts)

    assert_equal texts.size, batch.size
    assert(batch.all?(Kabosu::MorphemeList))
    assert_equal texts.map { snapshot.call(@tok_c.tokenize(_1)) }, batch.map(&snapshot)
    assert_empty @tok_c.tokenize_batch([])
  end

  def test_tokenize_batch_rejects_bad_input_as_a_whole
    assert_raises(ArgumentError) { @tok_c.tokenize_batch("東京") }
    assert_raises(ArgumentError) { @tok_c.tokenize_batch(["東京", 1]) }
    assert_raises(EncodingError) { @tok_c.tokenize_batch(["東京", "\xFF"]) }
    assert_raises(Kabosu::TokenizationError) { @tok_c.tokenize_batch(["東京", "a" * 50_000]) }
    assert_equal [%w[東京]], @tok_c.tokenize_batch(["東京"]).map(&:surfaces)
  end

  # ── Mixed input sizes ──

  # An analyzer's lattice never shrinks, so one that has seen a large document
  # is slow on short text ever after. Large and small inputs therefore use
  # separate analyzers: after one of each the tokenizer holds two.
  def test_large_inputs_do_not_share_an_analyzer_with_small_ones
    require "objspace"
    tokenizer = @dict.tokenizer
    short = "東京都に住んでいる"
    long = "吾輩は猫である。" * 1000
    expected = tokenizer.tokenize(short).surfaces
    small = ObjectSpace.memsize_of(tokenizer)

    assert_equal long, tokenizer.tokenize(long).to_text
    both = ObjectSpace.memsize_of(tokenizer)

    assert_operator both, :>, 2 * small, "a second, larger analyzer joined the small one"
    5.times { assert_equal expected, tokenizer.tokenize(short).surfaces }
    assert_equal long, tokenizer.tokenize(long).to_text
    assert_equal both, ObjectSpace.memsize_of(tokenizer), "each size went back to its own analyzer"
  end

  # A batch does the same text by text: one long text does not put the short
  # ones on the large analyzer.
  def test_a_batch_uses_an_analyzer_per_size_class
    require "objspace"
    short = "東京都に住んでいる"
    long = "吾輩は猫である。" * 1000
    one_by_one = @dict.tokenizer
    [short, long].each { one_by_one.tokenize(_1) }
    batched = @dict.tokenizer
    idle = ObjectSpace.memsize_of(batched)

    batched.tokenize_batch([short] * 3)
    only_small = ObjectSpace.memsize_of(batched)
    batched.tokenize_batch([short, long, short])

    assert_operator only_small, :>, idle
    assert_equal ObjectSpace.memsize_of(one_by_one), ObjectSpace.memsize_of(batched)
  end

  # ── Surface faithfully reconstructs input ──

  def test_surfaces_reconstruct_input
    input = "東京都に住んでいる"
    result = @tok_c.tokenize(input)
    assert_equal input, result.surfaces.join
  end

  # ── Multiple sequential tokenize calls (buffer reuse) ──

  def test_multiple_sequential_tokenize_calls
    inputs = %w[東京都に住んでいる 大阪も好きだ 食べました]
    inputs.each do |input|
      result = @tok_c.tokenize(input)
      assert_equal input, result.surfaces.join,
                   "Failed to reconstruct '#{input}' on sequential call"
    end
  end

  def test_repeated_tokenize_returns_consistent_results
    input = "東京都に住んでいる"
    result1 = @tok_c.tokenize(input)
    result2 = @tok_c.tokenize(input)
    assert_equal result1.surfaces, result2.surfaces
  end

  def test_shared_tokenizer_is_safe_across_threads
    threads = 8
    iterations = 200
    inputs = ["東京都に住んでいる", "大阪も好きだ", "食べました", "吾輩は猫である。"]
    failures = Queue.new

    workers = Array.new(threads) do |tid|
      Thread.new do
        iterations.times do |i|
          text = inputs[(tid + i) % inputs.length]
          surfaces = @tok_c.tokenize(text).surfaces.join
          failures << "mismatch for #{text.inspect}: got #{surfaces.inspect}" unless surfaces == text
        rescue StandardError => e
          failures << "#{e.class}: #{e.message}"
        end
      end
    end
    workers.each(&:join)

    assert failures.empty?, failures.size.times.map { failures.pop }.join("\n")
  end

  # ── mode ──

  def test_mode_is_the_symbol_it_was_created_with
    assert_equal :c, @tok_c.mode
    assert_equal :a, @tok_a.mode
    assert_equal Kabosu::MODE_B, @dict.create(mode: Kabosu::MODE_B).mode
    assert_equal :c, @dict.create.mode
    assert_equal :c, @dict.create(mode: nil).mode
  end

  def test_mode_round_trips
    %i[a b c].each do |mode|
      assert_equal mode, @dict.create(mode: @dict.create(mode: mode).mode).mode
    end
  end

  def test_mode_accepts_symbols_and_strings_in_either_case
    [:a, :A, "a", "A"].each do |mode|
      assert_equal :a, @dict.create(mode: mode).mode, "mode: #{mode.inspect}"
      assert_equal %w[東京 都], @dict.create(mode: mode).tokenize("東京都").surfaces
      assert_equal %w[東京 都], @tok_c.tokenize("東京都").first.split(mode: mode).surfaces
    end
  end

  def test_invalid_mode_raises_argument_error
    [:x, "AB", "", 1, [:a]].each do |mode|
      error = assert_raises(ArgumentError, "mode: #{mode.inspect}") { @dict.create(mode: mode) }
      assert_match(/invalid mode #{Regexp.escape(mode.inspect)}; expected :a, :b or :c/, error.message)
    end
  end

  # ── fields ──

  ALL_FIELDS = %i[surface pos_id normalized_form dictionary_form reading_form head_word_length
                  split_a split_b split_c word_structure synonym_group_ids user_data].freeze

  def test_fields_default_to_everything
    assert_equal ALL_FIELDS, @tok_c.fields
    assert_equal ALL_FIELDS, @dict.create(fields: nil).fields
  end

  def test_fields_can_be_set_and_read
    tok = @dict.create(mode: :c, fields: %i[surface pos_id])

    assert_equal %i[surface pos_id], tok.fields
    assert_raises(NoMethodError) { tok.fields = %i[surface pos_id reading_form] }
  end

  def test_every_field_round_trips_under_the_name_it_is_reported_as
    ALL_FIELDS.each do |field|
      fields = @dict.create(fields: [field]).fields

      assert_includes fields, field
      assert_equal fields, @dict.create(fields: fields).fields, "fields: #{fields.inspect}"
    end
  end

  def test_fields_accept_strings_symbols_sets_and_either_case
    expected = %i[surface reading_form synonym_group_ids]

    [%i[surface reading_form synonym_group_ids], %w[surface reading_form synonym_group_ids],
     %w[SURFACE Reading_Form SYNONYM_GROUP_IDS], Set[:surface, :reading_form, :synonym_group_ids]].each do |fields|
      assert_equal expected, @dict.create(fields: fields).fields, "fields: #{fields.inspect}"
    end
  end

  def test_fields_accept_sudachipy_and_older_kabosu_names
    { pos: :pos_id, part_of_speech: :pos_id, headword: :surface, reading: :reading_form,
      normalized: :normalized_form, dictionary: :dictionary_form, dictionary_form_word_id: :dictionary_form,
      index_form_length: :head_word_length, synonym_group_id: :synonym_group_ids }.each do |given, reported|
      assert_includes @dict.create(fields: [given]).fields, reported, "fields: [#{given.inspect}]"
    end
  end

  # The forms are stored relative to the headword and the splits need the
  # index form length, so sudachi.rs loads those along with them.
  def test_fields_report_what_is_actually_loaded
    assert_equal %i[surface normalized_form], @dict.create(fields: [:normalized_form]).fields
    assert_equal %i[head_word_length split_b], @dict.create(fields: [:split_b]).fields
    assert_equal %i[surface head_word_length split_a], @dict.create(mode: :a, fields: [:surface]).fields
  end

  def test_unloaded_fields_read_as_empty
    m = @dict.create(fields: %i[surface pos]).tokenize("東京都").first

    assert_equal %w[東京都 名詞], [m.surface, m.part_of_speech.first]
    assert_equal ["", "", []], [m.reading_form, m.normalized_form, m.synonym_group_ids]
    assert_empty m.split(mode: :a)
  end

  def test_unknown_fields_name_every_valid_one
    error = assert_raises(ArgumentError) { @dict.create(fields: %i[surface nope]) }

    assert_match(/unknown field :nope; expected one of: /, error.message)
    ALL_FIELDS.each { assert_includes error.message, _1.to_s }
  end

  def test_fields_must_be_a_collection_of_names
    assert_raises(ArgumentError) { @dict.create(fields: "surface") }
    assert_raises(ArgumentError) { @dict.create(fields: [1]) }
    assert_raises(ArgumentError) { @dict.create(fields: [nil]) }
  end

  def test_create_rejects_unknown_keywords
    assert_raises(ArgumentError) { @dict.create(mode: :c, foo: true) }
  end

  def test_create_projection_is_reserved
    assert_raises(NotImplementedError) { @dict.create(mode: :c, projection: :surface) }
  end

  def test_oov_forms_do_not_raise_and_fall_back_to_surface
    input = "zzz"
    list = @tok_c.tokenize(input)

    assert_equal [input], list.surfaces
    assert_equal [input], list.readings
    assert_equal [input], list.dictionary_forms
    assert_equal [input], list.normalized_forms
  end

  # ── debug? (immutable, set at creation) ──

  def test_debug_defaults_to_false
    refute @tok_c.debug?
  end

  def test_debug_can_be_set_only_at_creation
    tok = @dict.create(mode: :c, debug: true)
    assert tok.debug?
    assert_raises(NoMethodError) { tok.debug = false }
  end

  # ── internal_cost ──

  # The path cost belongs to one tokenization result. It used to be readable
  # from the tokenizer too, where it was whichever thread's call finished last.
  def test_internal_cost_belongs_to_the_result
    list = @tok_c.tokenize("東京都に住んでいる")

    assert_kind_of Integer, list.internal_cost
    assert_equal list.to_a.last.total_cost - list.first.total_cost, list.internal_cost
    assert_equal 0, @tok_c.tokenize("").internal_cost
    refute_respond_to @tok_c, :internal_cost
  end

  def test_only_tokenization_results_have_an_internal_cost
    assert_nil @dict.lookup("東京都").internal_cost
    assert_nil @tok_c.tokenize("東京都").first.split(mode: :a).internal_cost
  end

  # ── Kabosu.split_sentences ──

  def test_split_sentences_returns_array_of_strings
    result = Kabosu.split_sentences("東京都に住んでいる。大阪も好きだ。")

    assert_equal %w[東京都に住んでいる。 大阪も好きだ。], result
    assert_equal %w[行こう！ はい？ うん。], Kabosu.split_sentences("行こう！はい？うん。")
  end

  def test_split_sentences_preserves_full_text
    input = "「東京都に住んでいる。」と言った。\n  大阪も好きだ！ そうですか\n"
    result = Kabosu.split_sentences(input)

    assert_operator result.size, :>, 1
    assert_equal input, result.join
  end

  def test_split_sentences_single_sentence
    input = "東京都に住んでいる"
    result = Kabosu.split_sentences(input)
    assert_equal 1, result.size
    assert_equal input, result.first
  end

  def test_split_sentences_with_ranges
    input = "東京都に住んでいる。大阪も好きだ。"
    result = Kabosu.split_sentences(input, ranges: true)
    assert_operator result.size, :>=, 2
    assert(result.all?(Kabosu::SentenceRange))

    rebuilt = result.map(&:text).join
    assert_equal input, rebuilt
  end

  # `limit` is how many characters ahead sudachi.rs looks for the end of a
  # sentence. When there is none that close, the rest of the text comes back
  # as one sentence.
  def test_split_sentences_with_limit
    input = "東京都に住んでいる、大阪も好きだ、名古屋にも行きたい。はい"

    assert_equal %w[東京都に住んでいる、大阪も好きだ、名古屋にも行きたい。 はい], Kabosu.split_sentences(input, limit: 30)
    assert_equal [input], Kabosu.split_sentences(input, limit: 12)
  end

  # ── Sentence splitting with a dictionary checker ──
  #
  # The checker is meant to veto a boundary that falls inside a dictionary
  # word (the 。 of モーニング娘。). In sudachi.rs 0.7.0 it vetoes far more: a
  # one-character word ending on the boundary blocks it whenever any text
  # follows, and 。 is such a word. Fixed upstream by sudachi.rs #369, which
  # is not in a release yet.

  CHECKER_BUG = "sudachi.rs 0.7.0's checker vetoes every boundary whose punctuation is a dictionary word " \
                "(fixed by sudachi.rs #369, unreleased): unskip with the next sudachi.rs release".freeze

  def test_split_sentences_with_checker
    skip CHECKER_BUG

    assert_equal %w[株式会社テスト。 東京都に住んでいる。],
                 Kabosu.split_sentences("株式会社テスト。東京都に住んでいる。", with_checker: true)
  end

  def test_split_sentences_with_checker_keeps_a_word_whole
    skip CHECKER_BUG

    assert_equal %w[モーニング娘。が好きだ。 行こう！ はい],
                 Kabosu.split_sentences("モーニング娘。が好きだ。行こう！はい", dictionary: @dict)
  end

  # What does work in 0.7.0: the 。 inside モーニング娘。 is not a boundary,
  # and a mark that is not a dictionary word (！) still is one.
  def test_split_sentences_with_checker_consults_the_dictionary
    text = "モーニング娘。が好きだ。行こう！はい"

    assert_equal %w[モーニング娘。 が好きだ。 行こう！ はい], Kabosu.split_sentences(text)
    assert_equal %w[モーニング娘。が好きだ。行こう！ はい], Kabosu.split_sentences(text, dictionary: @dict)
    assert_equal %w[モーニング娘。が好きだ。行こう！ はい], Kabosu.split_sentences(text, with_checker: true)
  end

  def test_split_sentences_is_safe_across_threads
    threads = 8
    iterations = 100
    input = "東京都に住んでいる。大阪も好きだ。"
    failures = Queue.new

    workers = Array.new(threads) do
      Thread.new do
        iterations.times do
          result = Kabosu.split_sentences(input).join
          failures << "mismatch: got #{result.inspect}" unless result == input
        rescue StandardError => e
          failures << "#{e.class}: #{e.message}"
        end
      end
    end
    workers.each(&:join)

    assert failures.empty?, failures.size.times.map { failures.pop }.join("\n")
  end

  def test_split_sentences_validates_keyword_types
    assert_raises(ArgumentError) { Kabosu.split_sentences(123) }
    assert_raises(ArgumentError) { Kabosu.split_sentences("東京", limit: "12") }
    assert_raises(ArgumentError) { Kabosu.split_sentences("東京", limit: 0) }
    assert_raises(ArgumentError) { Kabosu.split_sentences("東京", with_checker: "yes") }
    assert_raises(ArgumentError) { Kabosu.split_sentences("東京", ranges: "yes") }
    assert_raises(ArgumentError) { Kabosu.split_sentences("東京", dictionary: 123) }
  end
end
