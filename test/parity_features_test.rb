require_relative "test_helper"
require_relative "parity/records"
require "kabosu"

# Feature parity with SudachiPy, beyond plain tokenization of the corpus
# (parity_test.rb): what do the two bindings return for edge-case inputs,
# Morpheme#split, lookups, normalization, hand-made OOV morphemes, field
# subsets, form morphemes, POS matchers, entries and a user dictionary?
#
# The expectations in test/parity/fixtures/features.json are SudachiPy's own
# answers (test/parity/dump_features.py) for the inputs in
# test/parity/cases.json, against the same dictionary, config and resources.
# test/parity/records.rb builds the same records from kabosu.
#
# Regenerate with: test/parity/setup.sh && ruby -Ilib test/parity/generate.rb
class ParityFeaturesTest < Minitest::Test
  include RequiresDictionary
  include ParityRecords

  MODES = { "A" => :a, "B" => :b, "C" => :c }.freeze

  def self.user_dic_for(system)
    @user_dics ||= {}
    @user_dics[system] ||= begin
      dir = Dir.mktmpdir
      Minitest.after_run { FileUtils.rm_rf(dir) }
      Kabosu.build_user_dict(ParityRecords::USER_CSV, output: File.join(dir, "user.dic"), system_dict: system)
    end
  end

  def setup
    super
    entry, reason = ParityFixtures.dictionary
    skip reason unless entry
    unless ParityFixtures.features_current?
      skip "Parity cases changed since fixtures were generated; regenerate fixtures"
    end

    @system = entry[:path]
    @dict = Kabosu::Dictionary.new(system_dict: @system)
    @py = ParityFixtures.features
  end

  # ── Tokenizing edge-case inputs ──

  # Empty and whitespace-only text, half-width kana, emoji and other non-BMP
  # characters, combining marks, newlines, and text at and over the input limit.
  def test_edge_case_inputs_tokenize_alike
    MODES.each do |name, mode|
      tokenizer = @dict.tokenizer(mode: mode)
      cases["tokenize"].zip(@py["tokenize"][name]).each do |spec, expected|
        text = expand(spec)
        label = "mode #{name}, #{text.size > 60 ? "#{text[0, 20]}… (#{text.bytesize} bytes)" : text.inspect}"

        if expected["error"]
          assert_raises(Kabosu::TokenizationError, "#{label}: SudachiPy rejects this input") { tokenizer.tokenize(text) }
        else
          list = tokenizer.tokenize(text)
          assert_equal expected, compact(list.map { record(_1) }), label
          assert_equal text, list.to_text, label
        end
      end
    end
  end

  # ── Morpheme#split ──

  def test_split_alike
    tokenizer = @dict.tokenizer
    %w[A B].each do |name|
      cases["split"].zip(@py["split"][name]).each do |text, expected|
        morphemes = tokenizer.tokenize(text).to_a
        label = "split to #{name} of #{text.inspect}"

        assert_equal expected, morphemes.map { |m| spans(m.split(mode: MODES[name], add_single: false)) }, label
        # Not comparable (it panics in SudachiPy 0.7.0), so checked by definition.
        with_single = expected.zip(morphemes).map { |parts, m| parts.empty? ? [span(m)] : parts }
        assert_equal with_single, morphemes.map { |m| spans(m.split(mode: MODES[name])) }, "#{label}, add_single"
      end
    end
  end

  def test_form_morphemes_alike
    tokenizer = @dict.tokenizer
    cases["fields_texts"].zip(@py["forms"]).each do |text, expected|
      got = tokenizer.tokenize(text).map { [span(_1.dictionary_form_morpheme), span(_1.normalized_form_morpheme)] }

      assert_equal expected, got, "form morphemes of #{text.inspect}"
    end
  end

  # ── Dictionary ──

  # SudachiPy's lookup returns the entries that match the whole query; kabosu's
  # returns every prefix match, of which those are the full-length ones.
  def test_lookup_alike
    @py["lookup"].each do |query, expected|
      found = @dict.lookup(query)
      whole = found.select { _1.end == query.bytesize }

      assert_equal expected, whole.map { entry(_1) }, "lookup(#{query.inspect})"
      assert(whole.all? { _1.surface == query && _1.begin_c.zero? && _1.end_c == query.size })
      assert(found.all? { query.start_with?(_1.surface) })
    end
  end

  def test_lookup_all_entries_alike
    @py["lookup_all_entries"].each do |query, expected|
      got = @dict.lookup_all_entries(query).map { record(_1) + [spans(_1.split(mode: :a, add_single: false))] }

      assert_equal expected, got, "lookup_all_entries(#{query.inspect})"
    end
  end

  def test_normalize_alike
    @py["normalize"].each do |text, expected|
      assert_equal expected, @dict.normalize(text), "normalize(#{text.inspect})"
    end
  end

  def test_oov_morphemes_alike
    cases["oov"].zip(@py["oov"]).each do |spec, expected|
      m = @dict.oov_morpheme(@dict.pos_list.index(spec["pos"]), spec["surface"],
                             reading: spec["reading"], normalized_form: spec["normalized_form"],
                             dictionary_form: spec["dictionary_form"])
      got = { "record" => record(m),
              "split_a" => spans(m.split(mode: :a, add_single: false)),
              "split_a_add_single" => spans(m.split(mode: :a, add_single: true)),
              "dictionary_form_morpheme" => span(m.dictionary_form_morpheme) }

      assert_equal expected, got, "oov_morpheme(#{spec.inspect})"
    end
  end

  def test_entries_alike
    assert_equal(@py["entries"], @dict.entries.first(@py["entries"].size).map { [_1.word_id, _1.surface] })
  end

  # ── fields: ──

  # With a subset of fields, both bindings return the same values for the
  # fields that were loaded and the same empty values for those that were not.
  def test_field_subsets_alike
    @py["fields"].each do |expected|
      tokenizer = @dict.tokenizer(mode: MODES[expected["mode"]], fields: expected["fields"])
      label = "fields: #{expected["fields"].inspect}, mode #{expected["mode"]}"
      lists = cases["fields_texts"].map { tokenizer.tokenize(_1).to_a }

      assert_equal expected["records"], lists.map { |list| list.map { record(_1) } }, label
      assert_equal expected["split_a"],
                   lists.map { |list| list.map { spans(_1.split(mode: :a, add_single: false)) } }, "#{label}, split"
    end
  end

  # ── Parts of speech ──

  def test_pos_matchers_alike
    nouns = @dict.pos_matcher(["名詞"])
    @py["pos"]["matchers"].each do |expected|
      matcher = @dict.pos_matcher(*expected["patterns"])
      label = "pos_matcher(#{expected["patterns"].inspect})"

      assert_equal expected["matched"], matcher.to_a, label
      assert_equal expected.values_at("inverted", "or_nouns", "and_nouns", "minus_nouns"),
                   [~matcher, matcher | nouns, matcher & nouns, matcher - nouns].map(&:size), "#{label}, set operations"
    end
  end

  def test_pos_of_alike
    assert_equal @py["pos"]["pos_count"], @dict.pos_list.size
    @py["pos"]["pos_of"].each do |id, expected|
      got = @dict.pos_of(Integer(id))
      expected.nil? ? assert_nil(got, "pos_of(#{id})") : assert_equal(expected, got, "pos_of(#{id})")
    end
  end

  # ── User dictionary ──

  # Built by kabosu from test/parity/user_dict.csv; SudachiPy loaded the same
  # binary. It adds a part of speech the system dictionary does not have.
  def test_user_dictionary_alike
    expected = @py["user_dictionary"]
    dict = Kabosu::Dictionary.new(system_dict: @system, user_dicts: [self.class.user_dic_for(@system)])
    lists = cases["user_dict_texts"].map { dict.tokenizer.tokenize(_1).to_a }

    assert_equal(expected["records"], lists.map { |list| list.map { record(_1) } })
    assert_equal(expected["split_a"], lists.map { |list| list.map { spans(_1.split(mode: :a, add_single: false)) } })
    expected["lookup"].each do |query, entries|
      assert_equal entries, dict.lookup(query).select { _1.end == query.bytesize }.map { entry(_1) }, query
    end
    assert_equal expected["pos_count"], dict.pos_list.size
    assert_equal expected["last_pos"], dict.pos_list.last
    assert_equal expected["pos_count"] - 1, @dict.pos_list.size, "the user dictionary added one part of speech"
  end

  private

  def spans(list)
    list.map { span(_1) }
  end
end
