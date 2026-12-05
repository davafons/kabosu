require_relative "test_helper"
require "kabosu"

# A morpheme's part of speech comes from a table owned by its own dictionary.
# It used to come from a process-wide cache keyed by the dictionary's memory
# address, so a new dictionary allocated where a collected one had lived was
# handed the old dictionary's parts of speech.
class PosTableTest < Minitest::Test
  include RequiresDictionary

  HEADER = "index_form,left_id,right_id,cost,headword,pos1,pos2,pos3,pos4,pos5,pos6," \
           "reading_form,normalized_form,dictionary_form,split_a,split_b,split_c," \
           "word_structure,synonym_groups,user_data".freeze
  WORD = "ズィーガンボルト".freeze

  # Two user dictionaries that each add ONE new part of speech. Both get the
  # same id (the first free one), with different contents.
  def self.user_dics(system)
    @user_dics ||= {}
    @user_dics[system] ||= begin
      dir = Dir.mktmpdir
      Minitest.after_run { FileUtils.rm_rf(dir) }
      %w[甲種 乙種].to_h do |kind|
        csv = File.join(dir, "#{kind}.csv")
        File.write(csv, "#{HEADER}\n#{WORD},5142,5142,3000,,名詞,普通名詞,#{kind},*,*,*,#{WORD},,,,,,,,\n")
        [kind, Kabosu.build_user_dict(csv, output: File.join(dir, "#{kind}.dic"), system_dict: system)]
      end
    end
  end

  def setup
    super
    # The smallest installed dictionary: this loads a few hundred of them.
    @system = Kabosu::DictManager.new.readable.min_by { File.size(_1[:path]) }[:path]
    @user_dics = self.class.user_dics(@system)
  end

  def test_dictionaries_that_reuse_an_address_keep_their_own_parts_of_speech
    wrong = []
    15.times do |i|
      @user_dics.each do |kind, path|
        pos = part_of_speech_with(path)
        wrong << "round #{i}: #{kind} dictionary answered #{pos.inspect}" unless pos[2] == kind
        GC.start
      end
    end

    assert_empty wrong.first(5), "#{wrong.size} of 30 lookups returned another dictionary's part of speech"
  end

  def test_the_same_id_means_different_things_in_two_live_dictionaries
    first, second = @user_dics.map { |_kind, path| Kabosu::Dictionary.new(system_dict: @system, user_dicts: [path]) }
    a = first.create.tokenize(WORD).first
    b = second.create.tokenize(WORD).first

    assert_equal a.part_of_speech_id, b.part_of_speech_id
    assert_equal %w[甲種 乙種], [a.part_of_speech[2], b.part_of_speech[2]]
  end

  def test_part_of_speech_is_frozen_and_shared_per_dictionary
    dict = Kabosu::Dictionary.new(system_dict: @system)
    a, b = dict.create.tokenize("猫と犬").select { _1.part_of_speech.first == "名詞" }

    assert_same a.part_of_speech, b.part_of_speech
    assert_predicate a.part_of_speech, :frozen?
    assert(a.part_of_speech.all?(&:frozen?))
  end

  def test_part_of_speech_outlives_its_dictionary
    morphemes = Kabosu::Dictionary.new(system_dict: @system).create.tokenize("東京都に住んでいる").to_a
    expected = morphemes.map { _1.part_of_speech.dup }
    3.times { GC.start(full_mark: true, immediate_sweep: true) }
    GC.compact if GC.respond_to?(:compact)

    assert_equal expected, morphemes.map(&:part_of_speech)
  end

  private

  # Through #lookup rather than a tokenizer, so nothing but this method's
  # locals keeps the dictionary alive and its address is free to be reused.
  def part_of_speech_with(user_dic)
    dict = Kabosu::Dictionary.new(system_dict: @system, user_dicts: [user_dic])
    dict.lookup(WORD).find(&:user?).part_of_speech
  end
end
