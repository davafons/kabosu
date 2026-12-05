module Kabosu
  # An ordered list of morphemes: the result of Tokenizer#tokenize,
  # Dictionary#lookup or Morpheme#split, or any Array of morphemes.
  #
  # A list that comes from the analyzer is lazy. The analysis result lives in
  # native memory and Morpheme objects are only made when asked for: one for
  # `list[i]`, all of them when the list is iterated, and none by the bulk
  # readers such as #surfaces. An index answers with the same object each
  # time; only threads racing to be the first to read a list can each get an
  # object of their own for an index, and those are == and interchangeable.
  class MorphemeList
    include Enumerable

    # The lattice path cost of a tokenization; nil for any other list.
    attr_reader :internal_cost

    # source is an Array of morphemes, or a native analysis result.
    def initialize(source, internal_cost: nil)
      if source.respond_to?(:morpheme_at)
        @native = source
        @size = source.size
        @internal_cost = internal_cost || source.internal_cost
      else
        @morphemes = source.to_a
        @size = @morphemes.size
        @internal_cost = internal_cost
      end
    end

    attr_reader :size
    alias length size

    def empty?
      @size.zero?
    end

    def each
      return enum_for(:each) { @size } unless block_given?

      morphemes.each { yield _1 }
      self
    end

    # Like Array#[]: `list[i]` is one morpheme (or nil), while `list[range]`
    # and `list[start, length]` are an Array of them.
    def [](index, length = nil)
      return to_a[index, length] if length
      return to_a[index] unless index.is_a?(Integer)

      index += @size if index.negative?
      morpheme_at(index) if index.between?(0, @size - 1)
    end
    alias slice []

    def first(count = nil)
      return self[0] unless count
      raise ArgumentError, "negative array size" if count.negative?

      self[0, count]
    end

    def last(count = nil)
      return self[-1] unless count
      raise ArgumentError, "negative array size" if count.negative?

      self[[@size - count, 0].max, count]
    end

    def to_a
      morphemes.dup
    end

    # The bulk readers below take one native call for the whole list and make
    # no Morpheme objects: prefer them to `list.map(&:surface)` and the like.

    def surfaces
      @native ? @native.surfaces : map(&:surface)
    end

    def readings
      @native ? @native.reading_forms : map(&:reading_form)
    end

    def dictionary_forms
      @native ? @native.dictionary_forms : map(&:dictionary_form)
    end

    def normalized_forms
      @native ? @native.normalized_forms : map(&:normalized_form)
    end

    def parts_of_speech
      @native ? @native.parts_of_speech : map(&:part_of_speech)
    end

    def total_costs
      @native ? @native.total_costs : map(&:total_cost)
    end

    def synonym_group_ids
      map(&:synonym_group_ids)
    end

    # The surfaces joined back into the text they were cut from.
    def to_text
      surfaces.join
    end

    # The surfaces separated by spaces (wakati-gaki), as SudachiPy prints a list.
    def to_s
      surfaces.join(" ")
    end

    # jpdb-style grouping: each content word together with the inflectional
    # suffixes and auxiliaries that cling to it, as an Array of Arrays of
    # morphemes. Done natively for analyzer results; the Ruby version below
    # gives the same answer for any other list.
    def group_morphemes
      return @native.group_morphemes if @native

      each_with_object([]) do |morpheme, groups|
        group = groups.last
        if group && content_word?(group.first) && extends_group?(morpheme, group.last)
          group << morpheme
        else
          groups << [morpheme]
        end
      end
    end

    # Filter morphemes by POS. Accepts a PosMatcher or an array pattern.
    # Returns a new MorphemeList with only matching morphemes.
    #
    #   list.select_pos(Kabosu::PosMatcher.nouns)
    #   list.select_pos(["名詞", "固有名詞"])
    #
    def select_pos(matcher_or_pattern)
      self.class.new(coerce_to_matcher(matcher_or_pattern).filter(self))
    end

    # Inverse of select_pos. Returns a new MorphemeList excluding matching morphemes.
    def reject_pos(matcher_or_pattern)
      self.class.new(coerce_to_matcher(matcher_or_pattern).reject(self))
    end

    def inspect
      cost = " cost=#{@internal_cost}" if @internal_cost
      "#<Kabosu::MorphemeList (#{@size} morphemes)#{cost}: #{surfaces.join(" | ")}>"
    end

    private

    # index must be within 0...size.
    def morpheme_at(index)
      return @morphemes[index] if @complete || !@native

      (@morphemes ||= Array.new(@size))[index] ||= @native.morpheme_at(index)
    end

    # Every morpheme, made in one native call. Morphemes that were already
    # handed out one by one stay the objects they were.
    def morphemes
      return @morphemes if @complete || !@native

      already_made = @morphemes
      @morphemes = @native.morphemes
      already_made&.each_with_index { |morpheme, index| @morphemes[index] = morpheme if morpheme }
      @complete = true
      @morphemes
    end

    def coerce_to_matcher(matcher_or_pattern)
      case matcher_or_pattern
      when PosMatcher
        matcher_or_pattern
      when Array
        PosMatcher.new(matcher_or_pattern)
      else
        raise ArgumentError, "expected a PosMatcher or an Array pattern, got #{matcher_or_pattern.class}"
      end
    end

    # ── group_morphemes: mirrors ext/kabosu/src/grouping.rs ──

    FUNCTION_WORDS = %w[助詞 助動詞 補助記号 記号 空白].freeze
    INFLECTING_WORDS = %w[動詞 形容詞 形状詞].freeze
    CLAUSE_BOUNDARY_PARTICLES = %w[ながら たら ば と のに から ので けれど けど つつ なり や か かどうか とも].freeze
    private_constant :FUNCTION_WORDS, :INFLECTING_WORDS, :CLAUSE_BOUNDARY_PARTICLES

    def content_word?(morpheme)
      !FUNCTION_WORDS.include?(morpheme.part_of_speech[0])
    end

    def extends_group?(morpheme, prev)
      pos = morpheme.part_of_speech
      case pos[0]
      when "助動詞"
        true
      when "助詞"
        return false if clause_boundary?(morpheme)

        # 副助詞 clings to a preceding verb/adjective (e.g. たり/だり)
        pos[1] == "接続助詞" || (pos[1] == "副助詞" && INFLECTING_WORDS.include?(prev.part_of_speech[0]))
      when "動詞"
        # te-form auxiliary chain: て/で + いる/ある/くる/etc.
        pos[1] == "非自立可能" && prev.part_of_speech[0] == "助詞" && %w[て で].include?(prev.surface)
      else
        false
      end
    end

    # Whether a particle starts a new clause rather than attaching to the word
    # before it. Contrastive が (接続助詞) does, unlike subject が (格助詞).
    def clause_boundary?(particle)
      CLAUSE_BOUNDARY_PARTICLES.include?(particle.surface) ||
        (particle.part_of_speech[1] == "接続助詞" && particle.surface == "が")
    end
  end
end
