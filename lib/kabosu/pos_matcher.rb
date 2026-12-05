module Kabosu
  # Decides whether a part of speech is one of a chosen set.
  #
  # A matcher is defined by patterns or by a block, and works on anything: a
  # Morpheme, or a raw part-of-speech Array.
  #
  #   # Single pattern (array of strings; "*" or nil = match anything)
  #   PosMatcher.new(["名詞", "固有名詞", "*", "*"])
  #
  #   # Multiple patterns (matches if any pattern matches)
  #   PosMatcher.new(["名詞", "固有名詞"], ["動詞", "*", "*", "*"])
  #
  #   # From a block
  #   PosMatcher.new { |pos| pos[0] == "名詞" }
  #
  # A matcher made by Dictionary#pos_matcher (or #bind) is also bound to that
  # dictionary: it has decided every part of speech the dictionary has up
  # front, so matching one of its morphemes is a single table lookup with no
  # string comparison. Anything else it is asked about (a raw Array, a morpheme
  # of another dictionary) still goes through the patterns or the block.
  class PosMatcher
    # The dictionary this matcher is bound to, or nil.
    attr_reader :dictionary

    def initialize(*patterns, dictionary: nil, &block)
      if block
        raise ArgumentError, "cannot supply both patterns and a block" unless patterns.empty?

        @proc = block
      elsif patterns.empty?
        raise ArgumentError, "must supply at least one pattern or a block"
      else
        @patterns = patterns.map(&:freeze).freeze
      end

      @dictionary = dictionary
      # Morpheme#part_of_speech returns the dictionary's own frozen Array for
      # that part of speech, the same object every time. Keying the verdicts by
      # identity therefore finds them without comparing a single String, and
      # cannot confuse this dictionary's parts of speech with another's.
      @verdicts = dictionary && decide_all(dictionary.pos_list)

      freeze
    end

    # The same matcher, bound to a dictionary.
    def bind(dictionary)
      return self if dictionary.equal?(@dictionary)

      matcher = self
      PosMatcher.new(dictionary: dictionary) { |pos| matcher.match?(pos) }
    end

    def bound?
      !@dictionary.nil?
    end

    # Returns true if the morpheme (or raw POS array) matches this matcher.
    def match?(morpheme_or_pos)
      pos = extract_pos(morpheme_or_pos)
      verdict = @verdicts && @verdicts[pos]
      verdict.nil? ? decide(pos) : verdict
    end
    alias === match?
    alias call match?

    def to_proc
      method(:match?).to_proc
    end

    # Return matching morphemes as an Array.
    def filter(morphemes)
      morphemes.select { |m| match?(m) }
    end

    # Return non-matching morphemes as an Array.
    def reject(morphemes)
      morphemes.reject { |m| match?(m) }
    end

    # Union: matches if either matcher matches.
    def |(other)
      combine(other) { |pos| match?(pos) || other.match?(pos) }
    end

    # Intersection: matches if both matchers match.
    def &(other)
      combine(other) { |pos| match?(pos) && other.match?(pos) }
    end

    # Difference: matches self but not other.
    def -(other)
      combine(other) { |pos| match?(pos) && !other.match?(pos) }
    end
    alias difference -

    # Complement: matches whatever this matcher does not.
    def ~
      PosMatcher.new(dictionary: @dictionary) { |pos| !match?(pos) }
    end
    alias invert ~

    # ── Bound matchers only ──

    # Yields every part of speech of the dictionary that matches, in id order.
    def each(&block)
      return enum_for(:each) { size } unless block

      verdicts.each { |pos, matched| block.call(pos) if matched }
      self
    end

    # The ids of the matching parts of speech (see Morpheme#part_of_speech_id).
    def ids
      verdicts.each_value.with_index.filter_map { |matched, id| id if matched }
    end

    # How many of the dictionary's parts of speech match.
    def size
      verdicts.each_value.count(true)
    end
    alias length size

    def empty?
      verdicts.each_value.none?
    end

    # The matching parts of speech of the dictionary.
    def to_a
      each.to_a
    end

    def inspect
      return "#<Kabosu::PosMatcher #{size} of #{verdicts.size} parts of speech>" if bound?

      "#<Kabosu::PosMatcher #{@patterns ? @patterns.map(&:inspect).join(" | ") : "block"}>"
    end
    alias to_s inspect

    # ── Pre-built matchers ──

    def self.nouns
      @nouns ||= new(["名詞"])
    end

    def self.verbs
      @verbs ||= new(["動詞"])
    end

    def self.adjectives
      @adjectives ||= new(["形容詞"])
    end

    def self.particles
      @particles ||= new(["助詞"])
    end

    def self.auxiliary_verbs
      @auxiliary_verbs ||= new(["助動詞"])
    end

    def self.adverbs
      @adverbs ||= new(["副詞"])
    end

    def self.proper_nouns
      @proper_nouns ||= new(%w[名詞 固有名詞])
    end

    private

    # The verdict table, in id order. Only bound matchers have one.
    def verdicts
      @verdicts or raise ArgumentError,
                         "this PosMatcher is not bound to a dictionary; use Dictionary#pos_matcher or #bind"
    end

    # The result stays bound when both sides know the same dictionary.
    def combine(other, &)
      raise ArgumentError, "expected a PosMatcher, got #{other.class}" unless other.is_a?(PosMatcher)

      PosMatcher.new(dictionary: (@dictionary if @dictionary.equal?(other.dictionary)), &)
    end

    def decide_all(pos_list)
      pos_list.each_with_object({}.compare_by_identity) { |pos, verdicts| verdicts[pos] = decide(pos) }.freeze
    end

    def decide(pos)
      if @proc
        @proc.call(pos) ? true : false
      else
        @patterns.any? { |pattern| pattern_match?(pattern, pos) }
      end
    end

    def extract_pos(morpheme_or_pos)
      if morpheme_or_pos.is_a?(Array)
        morpheme_or_pos
      elsif morpheme_or_pos.respond_to?(:part_of_speech)
        morpheme_or_pos.part_of_speech
      else
        raise ArgumentError, "expected an Array or an object responding to #part_of_speech"
      end
    end

    def pattern_match?(pattern, pos)
      pattern.each_with_index.all? do |slot, i|
        slot.nil? || slot == "*" || slot == pos[i]
      end
    end
  end
end
