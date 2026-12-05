# frozen_string_literal: true

require_relative "kabosu/version"

# Load the native extension. Precompiled gems place it under a per-Ruby-version
# subdirectory (lib/kabosu/3.3/kabosu.bundle, etc.); a source build leaves it
# at lib/kabosu/kabosu.{bundle,so}. Try the version-suffixed path first, fall
# back to the flat path so dev/source builds keep working.
begin
  major_minor = RUBY_VERSION.split(".").take(2).join(".")
  require_relative "kabosu/#{major_minor}/kabosu"
rescue LoadError
  require_relative "kabosu/kabosu"
end

require_relative "kabosu/dict_manager"
require_relative "kabosu/pos_matcher"
require_relative "kabosu/morpheme_list"
require_relative "kabosu/railtie" if defined?(Rails::Railtie)

# The native extension defines the classes below and the native halves of
# their methods (named with a leading underscore, private). This file adds the
# public, keyword-argument API on top.
#
# The error classes are defined natively too, so the extension raises them
# directly (ext/kabosu/src/errors.rs):
#
#   Kabosu::Error < StandardError   anything else that goes wrong natively
#   Kabosu::ConfigError             a config file is missing, unreadable or invalid
#   Kabosu::DictionaryError         a dictionary cannot be loaded, read or built
#   Kabosu::LookupError             Dictionary#lookup / #lookup_all_entries failed
#   Kabosu::TokenizationError       Tokenizer#tokenize / Morpheme#split failed
#   Kabosu::SentenceSplitError      Kabosu.split_sentences failed
module Kabosu
  MODE_A = :a
  MODE_B = :b
  MODE_C = :c

  private_constant :NativeMorphemeList

  class SentenceRange
    attr_reader :start, :end, :text

    def initialize(start, finish, text)
      @start = start
      @end = finish
      @text = text
    end

    def to_a
      [@start, @end, @text]
    end
  end

  # Argument checks shared by the public entry points.
  module Arguments
    module_function

    # A filesystem path from a String or anything with #to_path (Pathname).
    def path(value, name)
      File.path(value)
    rescue TypeError
      raise ArgumentError, "#{name} must be a String or Pathname, got #{value.class}"
    end

    def optional_path(value, name)
      value.nil? ? nil : path(value, name)
    end

    def string(value, name)
      raise ArgumentError, "#{name} must be a String, got #{value.class}" unless value.is_a?(String)

      value
    end

    def boolean(value, name)
      raise ArgumentError, "#{name} must be true or false" unless [true, false].include?(value)

      value
    end
  end
  private_constant :Arguments

  class Dictionary
    DEFAULT_CONFIG_PATH = File.expand_path("kabosu/resources/sudachi.json", __dir__).freeze

    class << self
      # Loads a dictionary. Give the system dictionary explicitly, or a config
      # file that names one; paths may be Strings or Pathnames.
      #
      #   Kabosu::Dictionary.new(system_dict: Kabosu::Dictionary.path)
      #   Kabosu::Dictionary.new(system_dict: path, user_dicts: ["names.dic"])
      #   Kabosu::Dictionary.new(config: "sudachi.json")
      def new(config: nil, system_dict: nil, user_dicts: nil)
        config = Arguments.optional_path(config, "config")
        system_dict = Arguments.optional_path(system_dict, "system_dict")
        unless user_dicts.nil? || user_dicts.is_a?(Array)
          raise ArgumentError, "user_dicts must be an Array of paths or nil"
        end
        raise ArgumentError, "either config or system_dict is required" if config.nil? && system_dict.nil?

        user_dicts = user_dicts&.map { Arguments.path(_1, "user_dicts") }

        # Default to the sudachi.json bundled with this gem when only
        # system_dict is given. sudachi.rs's own default config path is
        # captured via env!("CARGO_MANIFEST_DIR") and doesn't exist on
        # consumers' machines once the gem is precompiled and shipped.
        _new(config || DEFAULT_CONFIG_PATH, system_dict, user_dicts)
      end

      def install(edition = "core", version: nil)
        dict_manager.install(edition, version: version)
      end

      def path(edition: nil)
        dict_manager.find(edition: edition)
      end

      def list
        dict_manager.installed
      end

      private :_new

      private

      def dict_manager
        @dict_manager ||= DictManager.new
      end
    end

    # Creates a tokenizer. One tokenizer can be shared by any number of
    # threads.
    #
    # mode::   :a, :b or :c (default), the unit the text is split into.
    # fields:: the word-info fields to load, e.g. %i[surface pos_id]; nil
    #          loads all of them. Accessors for fields that were left out
    #          return empty values, and Morpheme#split needs split_a/split_b.
    # debug::  have sudachi.rs print the lattice while tokenizing.
    def tokenizer(mode: MODE_C, fields: nil, debug: false, projection: nil)
      Arguments.boolean(debug, "debug")
      raise NotImplementedError, "projection is not supported yet" unless projection.nil?

      fields = fields.to_a if fields.is_a?(Enumerable)
      _tokenizer(mode, fields, debug)
    end
    # The name this method had before SudachiPy renamed it. Not deprecated.
    alias create tokenizer

    # Every dictionary entry that is a prefix of text, as a MorphemeList over
    # text. The query is normalized first, as tokenization does.
    def lookup(text)
      MorphemeList.new(_lookup(Arguments.string(text, "text")))
    end

    # Every public dictionary entry as a standalone Morpheme (offsets cover its
    # own headword). Lazy: a `full` dictionary holds millions of entries, so
    # chain with `.lazy`, `.first(n)` or `.each` rather than `.to_a`.
    #
    #   dict.entries.lazy.select { _1.user? }.first(10)
    def entries(&block)
      return enum_for(:entries) unless block

      _each_entry(&block)
      self
    end

    # Like #lookup, but exact matches only and found by scanning every entry,
    # so it also finds entries that are not indexed for lookup. Slow; other
    # threads keep running during the scan.
    def lookup_all_entries(surface)
      MorphemeList.new(_lookup_all_entries(Arguments.string(surface, "surface")))
    end

    # Builds an out-of-vocabulary Morpheme by hand. The forms default to the
    # surface. pos_id comes from Morpheme#part_of_speech_id.
    #
    #   dict.oov_morpheme(pos_id, "ズィーガンボルト", reading: "ズィーガンボルト")
    def oov_morpheme(pos_id, surface, reading: nil, normalized_form: nil, dictionary_form: nil)
      raise ArgumentError, "pos_id must be an Integer" unless pos_id.is_a?(Integer)
      raise ArgumentError, "invalid part-of-speech id #{pos_id}" unless pos_id.between?(0, 0xFFFF)

      _oov_morpheme(pos_id, Arguments.string(surface, "surface"), reading, normalized_form, dictionary_form)
    end

    # A PosMatcher that knows this dictionary's parts of speech, so matching a
    # morpheme from it is a table lookup rather than a string comparison.
    #
    #   nouns = dict.pos_matcher(["名詞"])
    #   dict.pos_matcher(["名詞", "固有名詞"], ["動詞"])
    #   dict.pos_matcher { |pos| pos[5] == "終止形-一般" }
    #
    # A pattern that matches no part of speech in this dictionary is most
    # likely a typo, and raises ArgumentError.
    def pos_matcher(*patterns, &)
      # Also accept SudachiPy's shape: one list of patterns.
      first = patterns.first
      patterns = first if patterns.size == 1 && first.is_a?(Array) && !first.empty? && first.all?(Array)

      patterns.each do |pattern|
        next unless PosMatcher.new(pattern, dictionary: self).empty?

        raise ArgumentError, "POS pattern #{pattern.inspect} does not match any part of speech in this dictionary"
      end
      PosMatcher.new(*patterns, dictionary: self, &)
    end

    private :_tokenizer, :_lookup, :_each_entry, :_lookup_all_entries, :_oov_morpheme
  end

  class Tokenizer
    # Tokenizes text into a MorphemeList. Raises TokenizationError for input
    # over sudachi.rs's limit of 49,149 bytes; split longer text first, e.g.
    # with Kabosu.split_sentences.
    def tokenize(text)
      MorphemeList.new(_tokenize(Arguments.string(text, "text")))
    end

    # Tokenizes each text of an Array, returning one MorphemeList per text.
    #
    # The same as `texts.map { tokenize(_1) }`, but the GVL is released once
    # per 64 KB of text rather than once per text. With several threads
    # tokenizing short texts, that hand-off is what they spend their time
    # waiting for, so batching sentences is noticeably faster there. Every
    # text is checked before any is analyzed: one bad text fails the batch.
    def tokenize_batch(texts)
      raise ArgumentError, "texts must be an Array of Strings" unless texts.is_a?(Array) && texts.all?(String)

      _tokenize_batch(texts).map! { MorphemeList.new(_1) }
    end

    private :_tokenize, :_tokenize_batch
  end

  class Morpheme
    # The sub-units of this morpheme in a finer split mode, as a MorphemeList.
    #
    # A morpheme with no finer split gives an empty list, as in SudachiPy. Pass
    # add_single: true to get a list holding the morpheme itself instead, so
    # that `list.flat_map { _1.split(mode: :a, add_single: true).to_a }` is the
    # mode-A tokenization.
    def split(mode:, add_single: false)
      MorphemeList.new(_split(mode, Arguments.boolean(add_single, "add_single")))
    end

    # Where this morpheme sits in the tokenized text, in characters:
    # `text[m.char_range] == m.surface`.
    def char_range
      begin_c...end_c
    end

    # The same in bytes: `text.byteslice(m.byte_range) == m.surface`.
    # #begin and #end are byte offsets too.
    def byte_range
      self.begin...self.end
    end

    alias size length

    FIELDS = %i[surface part_of_speech part_of_speech_id dictionary_form normalized_form reading_form
                begin_c end_c begin end oov? dictionary_id word_id synonym_group_ids user_data].freeze

    # The morpheme as a Hash, keyed by reader name (`oov?` is `:oov`).
    def to_h
      deconstruct_keys(nil)
    end

    # For pattern matching:
    #
    #   case morpheme
    #   in { part_of_speech: ["名詞", *], surface: } then …
    #   end
    def deconstruct_keys(keys)
      (keys ? FIELDS.select { keys.include?(_1.to_s.delete_suffix("?").to_sym) } : FIELDS).to_h do |reader|
        [reader.to_s.delete_suffix("?").to_sym, public_send(reader)]
      end
    end

    private :_split
  end

  class << self
    # Compiles user-dictionary CSV(s) into a binary user dictionary. The result
    # loads only next to the system dictionary it was built against, so rebuild
    # whenever that changes (including the move to sudachi.rs 0.7).
    #
    #   Kabosu.build_user_dict("names.csv", output: "names.dic")
    #   Kabosu::Dictionary.new(system_dict: Kabosu::Dictionary.path, user_dicts: ["names.dic"])
    def build_user_dict(inputs, output:, system_dict: Dictionary.path, description: nil)
      inputs = Array(inputs).map { Arguments.path(_1, "inputs") }
      output = Arguments.path(output, "output")

      _build_user_dict(inputs, Arguments.path(system_dict, "system_dict"), output, description)
      output
    end

    # Splits text into sentences.
    #
    # limit::        how many characters ahead to look for the end of a
    #                sentence (default 4096). When there is none that close,
    #                the rest of the text is returned as one sentence.
    # ranges::       return SentenceRange objects (byte offsets plus text).
    # with_checker:: consult a dictionary so that a boundary does not fall
    #                inside a word (the 。 of モーニング娘。). Known bug in
    #                sudachi.rs 0.7.0: this also suppresses every boundary
    #                whose punctuation mark is a dictionary word, as 。 is,
    #                unless it ends the text. In practice most text comes back
    #                unsplit; leave the checker off until sudachi.rs ships the
    #                fix (its PR #369).
    # dictionary::   that dictionary: a Kabosu::Dictionary, which is reused, or
    #                the path of a system dictionary, which is loaded on every
    #                call (default: Dictionary.path). Implies with_checker.
    def split_sentences(text, limit: nil, with_checker: false, ranges: false, dictionary: nil)
      Arguments.string(text, "text")
      raise ArgumentError, "limit must be an Integer or nil" unless limit.nil? || limit.is_a?(Integer)
      raise ArgumentError, "limit must be greater than 0" if limit && limit < 1

      # No text is this long, and anything larger does not fit a native integer.
      limit = [limit, 0xFFFF_FFFF].min if limit

      Arguments.boolean(ranges, "ranges")
      dictionary = Arguments.path(dictionary, "dictionary") unless dictionary.nil? || dictionary.is_a?(Dictionary)
      checker = dictionary || (Dictionary.path if Arguments.boolean(with_checker, "with_checker"))

      sentences = _split_sentences(text, limit, checker, ranges)
      ranges ? sentences.map! { |start, finish, sentence| SentenceRange.new(start, finish, sentence) } : sentences
    end

    private :_build_user_dict, :_split_sentences
  end
end
