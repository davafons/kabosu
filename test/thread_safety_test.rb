require_relative "test_helper"
require_relative "conformance/corpus_helper"
require "kabosu"

# What kabosu promises about concurrency:
#
# * A Dictionary and a Tokenizer may be shared by any number of threads.
# * Tokenization runs with the GVL released, so those threads run in parallel.
# * Results (MorphemeList, Morpheme) are ordinary Ruby objects: usable from any
#   thread, alive for as long as they are referenced, whatever happens to the
#   tokenizer or dictionary that made them.
# * Ractors are refused, not supported.
class ThreadSafetyTest < Minitest::Test
  include RequiresDictionary

  THREADS = 12
  FIELDS = %i[surface part_of_speech dictionary_form normalized_form reading_form
              begin end begin_c end_c word_id total_cost oov?].freeze

  def setup
    super
    @system = Kabosu::Dictionary.path
    @dict = Kabosu::Dictionary.new(system_dict: @system)
    @corpus = ConformanceCorpus.lines
  end

  # ── Sharing ──

  def test_a_shared_tokenizer_gives_every_thread_the_single_threaded_answer
    tokenizer = @dict.tokenizer
    expected = @corpus.to_h { [_1, snapshot(tokenizer.tokenize(_1))] }

    failures = in_threads do |thread|
      40.times.flat_map do |round|
        text = @corpus[(thread + round) % @corpus.size]
        snapshot(tokenizer.tokenize(text)) == expected[text] ? [] : ["thread #{thread}: wrong for #{text.inspect}"]
      end
    end

    assert_empty failures.first(5)
  end

  def test_tokenizers_of_every_mode_share_one_dictionary_across_threads
    expected = %i[a b c].to_h { |mode| [mode, @corpus.map { snapshot(@dict.tokenizer(mode: mode).tokenize(_1)) }] }

    failures = in_threads do |thread|
      mode = %i[a b c][thread % 3]
      tokenizer = @dict.tokenizer(mode: mode)
      got = @corpus.map { snapshot(tokenizer.tokenize(_1)) }
      got == expected[mode] ? [] : ["thread #{thread}: mode #{mode} differs"]
    end

    assert_empty failures
  end

  def test_one_result_can_be_read_from_many_threads_at_once
    list = @dict.tokenizer.tokenize(@corpus.max_by(&:size))
    expected = snapshot(list)

    failures = in_threads do |thread|
      200.times.reject { snapshot(list) == expected }.map { "thread #{thread}: read #{_1} differs" }
    end

    assert_empty failures.first(5)
    assert(list.to_a.each_with_index.all? { |m, i| m.equal?(list[i]) })
  end

  def test_lookup_split_and_entries_from_many_threads
    word = "東京都"
    lookup = @dict.lookup(word).map(&:surface)
    parts = @dict.tokenizer.tokenize(word).first.split(mode: :a).surfaces
    entries = @dict.entries.first(50).map(&:surface)

    failures = in_threads do |thread|
      wrong = 30.times.reject do
        @dict.lookup(word).map(&:surface) == lookup &&
          @dict.tokenizer.tokenize(word).first.split(mode: :a).surfaces == parts &&
          @dict.entries.first(50).map(&:surface) == entries
      end
      wrong.map { "thread #{thread}: round #{_1} differs" }
    end

    assert_empty failures.first(5)
  end

  # ── Parallelism ──

  # While one thread is inside a native call that releases the GVL, another
  # can run Ruby code. Otherwise it only gets a turn when the timer preempts
  # the caller, every 100 ms: far less often than once per call.
  def test_other_threads_run_during_tokenization_and_dictionary_scans
    tokenizer = @dict.tokenizer
    text = "吾輩は猫である。名前はまだ無い。" * 1000 # 48 KB: a long call

    assert_equal 10, calls_another_thread_ran_during(10) { tokenizer.tokenize(text) }
    assert_equal 2, calls_another_thread_ran_during(2) { @dict.lookup_all_entries("東京都") }
    # The control: normalizing holds the GVL.
    assert_operator calls_another_thread_ran_during(10) { @dict.normalize(text) }, :<, 5
  end

  # ── Lifetimes under churn ──

  def test_tokenizers_and_dictionaries_created_and_dropped_concurrently
    text = "東京都に住んでいる"
    expected = snapshot(@dict.tokenizer.tokenize(text))

    failures = in_threads(6) do |thread|
      6.times.flat_map do |round|
        dict = round.even? ? @dict : Kabosu::Dictionary.new(system_dict: @system)
        results = Array.new(20) { dict.tokenizer.tokenize(text) }
        GC.start if ((thread + round) % 3).zero?
        results.all? { snapshot(_1) == expected } ? [] : ["thread #{thread} round #{round} differs"]
      end
    end

    assert_empty failures.first(5)
  end

  def test_results_outlive_everything_that_made_them_across_threads
    lists = in_threads(4) do
      Array.new(10) do
        dict = Kabosu::Dictionary.new(system_dict: @system)
        dict.tokenizer.tokenize("東京都に住んでいる")
      end
    end
    3.times { GC.start(full_mark: true, immediate_sweep: true) }
    GC.compact if GC.respond_to?(:compact)

    expected = snapshot(@dict.tokenizer.tokenize("東京都に住んでいる"))
    assert_equal [expected], lists.map { snapshot(_1) }.uniq
  end

  # ── GC ──

  def test_gc_stress_during_tokenization_and_reads
    tokenizer = @dict.tokenizer
    text = "東京都に住んでいる。"
    expected = snapshot(tokenizer.tokenize(text))

    stressed = with_gc_stress do
      list = tokenizer.tokenize(text)
      parts = list.first.split(mode: :a)
      [snapshot(list), snapshot(parts), list.group_morphemes.map { |g| g.map(&:surface) },
       @dict.lookup("東京都").map(&:part_of_speech), list[2].dictionary_form_morpheme.surface]
    end

    assert_equal expected, stressed[0]
    assert_equal %w[東京 都], stressed[1].map(&:first)
    assert_equal [%w[東京都], %w[に], %w[住ん で いる], %w[。]], stressed[2]
    assert_equal "住む", stressed[4]
  end

  def test_compaction_while_threads_tokenize
    skip "GC.compact is not available" unless GC.respond_to?(:compact)

    tokenizer = @dict.tokenizer
    expected = @corpus.to_h { [_1, snapshot(tokenizer.tokenize(_1))] }
    kept = []
    done = false
    compactor = Thread.new do
      until done
        GC.compact
        sleep 0.005
      end
    end

    failures = in_threads(6) do |thread|
      @corpus.flat_map do |text|
        list = tokenizer.tokenize(text)
        kept << list if thread.zero?
        snapshot(list) == expected[text] ? [] : ["thread #{thread}: wrong result for #{text.inspect}"]
      end
    end
    done = true
    compactor.join
    GC.compact

    assert_empty failures.first(5)
    assert_equal(@corpus.map { expected[_1] }, kept.map { snapshot(_1) })
  end

  # ── Processes ──

  def test_a_forked_child_can_keep_using_the_parents_objects
    skip "fork is not available" unless Process.respond_to?(:fork)

    tokenizer = @dict.tokenizer
    text = "東京都に住んでいる。"
    list = tokenizer.tokenize(text)
    in_threads(4) { tokenizer.tokenize(text) } # leave several analyzers pooled
    expected = [snapshot(list), @dict.lookup("東京都").map(&:surface)]

    reader, writer = IO.pipe
    pid = fork do
      reader.close
      child = [snapshot(list), snapshot(tokenizer.tokenize(text)), @dict.lookup("東京都").map(&:surface),
               in_threads(4) { snapshot(tokenizer.tokenize(text)) }.uniq.size]
      writer.write(Marshal.dump(child))
      writer.close
      exit!(0)
    end
    writer.close
    from_child = Marshal.load(reader.read) # rubocop:disable Security/MarshalLoad
    reader.close
    _, status = Process.wait2(pid)

    assert_predicate status, :success?
    assert_equal [expected[0], expected[0], expected[1], expected[0].size], from_child
    assert_equal expected[0], snapshot(tokenizer.tokenize(text)), "the parent still works after the fork"
  end

  # ── Ractors ──

  # Not supported, and refused rather than left to crash: the extension is not
  # marked Ractor-safe, so Ruby raises as soon as a non-main Ractor calls into
  # it, and its objects can be neither shared with nor copied into a Ractor.
  def test_ractors_are_refused
    skip "Ractor is not available" unless defined?(Ractor)

    error = ractor_error { Ractor.new(@system) { |path| Kabosu::Dictionary.new(system_dict: path) } }
    assert_kind_of Ractor::UnsafeError, error
    refute_kind_of Kabosu::Error, error

    assert_raises(Ractor::Error) { Ractor.make_shareable(@dict) }
    assert_raises(Ractor::Error) { Ractor.make_shareable(@dict.tokenizer) }
    refute Ractor.shareable?(@dict.tokenizer.tokenize("東京"))
    assert_raises(TypeError, Ractor::Error) { ractor_value(Ractor.new(@dict, &:tokenizer)) }
  end

  private

  def snapshot(list)
    list.map { |m| FIELDS.map { m.public_send(_1) } }
  end

  # Runs the block in `count` threads at once and returns their results,
  # flattened. Exceptions propagate.
  def in_threads(count = THREADS, &block)
    gate = Queue.new
    threads = Array.new(count) do |index|
      Thread.new do
        gate.pop
        block.call(index)
      end
    end
    count.times { gate << :go }
    threads.flat_map(&:value)
  end

  # Of `calls` calls of the block, how many a busy second thread made progress
  # during.
  def calls_another_thread_ran_during(calls)
    counter = 0
    spinning = true
    spinner = Thread.new { counter += 1 while spinning }
    Thread.pass until counter.positive?

    calls.times.count do
      before = counter
      yield
      counter > before
    end
  ensure
    spinning = false
    spinner.join
  end

  def with_gc_stress
    GC.stress = true
    yield
  ensure
    GC.stress = false
  end

  # Ractor#take was replaced by Ractor#value in Ruby 3.5.
  def ractor_value(ractor)
    ractor.respond_to?(:value) ? ractor.value : ractor.take
  end

  # The error a Ractor died of.
  def ractor_error
    original_report = Thread.report_on_exception
    Thread.report_on_exception = false
    verbose = $VERBOSE
    $VERBOSE = nil # "Ractor is experimental"
    ractor_value(yield)
    nil
  rescue Ractor::RemoteError => e
    e.cause
  ensure
    $VERBOSE = verbose
    Thread.report_on_exception = original_report
  end
end
