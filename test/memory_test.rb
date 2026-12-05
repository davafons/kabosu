require_relative "test_helper"
require "kabosu"
require "objspace"
require "timeout"

# Native memory must be owned by the Ruby object that created it and go away
# with it. These run enough churn that a per-tokenizer or per-dictionary leak
# shows up as hundreds of megabytes of resident memory, far above the bounds.
class MemoryTest < Minitest::Test
  include RequiresDictionary

  TEXT = ("東京都に住んでいる。吾輩は猫である。名前はまだ無い。" * 4).freeze

  # About 45 KB: close to the most one call takes.
  DOCUMENT = ("東京都に住んでいる。大阪も好きだ。" * 900).freeze

  class Interruption < StandardError
  end

  def setup
    super
    skip "needs ps to read resident memory" if resident_mb.zero?
    @path = Kabosu::Dictionary.path
  end

  # Every tokenizer used to leave its analyzer (and a reference to the
  # dictionary) behind in a thread-local cache: 5000 short-lived tokenizers
  # grew the process by 2.4 GB.
  def test_short_lived_tokenizers_do_not_accumulate
    dict = Kabosu::Dictionary.new(system_dict: @path)
    growth = resident_growth do
      5000.times { dict.create.tokenize(TEXT) }
    end

    assert_operator growth, :<, 400, "5000 short-lived tokenizers grew resident memory by #{growth} MB"
  end

  # The same cache kept every dictionary that had ever tokenized mapped: 20 of
  # them added 1.3 GB.
  def test_short_lived_dictionaries_do_not_accumulate
    growth = resident_growth do
      20.times do
        Kabosu::Dictionary.new(system_dict: @path).create.tokenize(TEXT)
        GC.start
      end
    end

    assert_operator growth, :<, 300, "20 short-lived dictionaries grew resident memory by #{growth} MB"
  end

  # Native memory is visible to ObjectSpace (and reported to the GC, which is
  # what keeps the churn above bounded).
  def test_native_memory_is_reported
    dict = Kabosu::Dictionary.new(system_dict: @path)
    tokenizer = dict.tokenizer
    idle = ObjectSpace.memsize_of(tokenizer)
    short = tokenizer.tokenize("東京都")
    long = tokenizer.tokenize(TEXT)

    assert_operator ObjectSpace.memsize_of(tokenizer), :>, idle + 10_000, "a used tokenizer holds an analyzer"
    assert_operator ObjectSpace.memsize_of(native(long)), :>, ObjectSpace.memsize_of(native(short))
    assert_operator ObjectSpace.memsize_of(native(short)), :>, "東京都".bytesize
    assert_operator ObjectSpace.memsize_of(short.first), :>, 0
    assert_operator ObjectSpace.memsize_of(dict), :>, 0
  end

  # The parts of a split read the text of the list they were split from: that
  # buffer is counted once, by its owner.
  def test_a_split_list_does_not_count_the_input_it_shares
    list = Kabosu::Dictionary.new(system_dict: @path).tokenizer.tokenize("#{"あ" * 3000}東京都")
    parts = list.last.split(mode: :a)

    assert_equal %w[東京 都], parts.surfaces
    assert_operator ObjectSpace.memsize_of(native(parts)), :<, ObjectSpace.memsize_of(native(list)) / 10
    assert_operator ObjectSpace.memsize_of(native(parts)), :>, 0
  end

  # Ruby raises Thread#raise, Timeout and Thread#kill from the point where a
  # call takes the GVL back. That jump used to skip the cleanup: each
  # interrupted call of a 45 KB text left its analyzer, its result and a
  # reference to the dictionary behind, about 15 MB a time, 1.5 GB over this test.
  def test_an_exception_raised_into_a_tokenizing_thread_leaks_nothing
    dict = Kabosu::Dictionary.new(system_dict: @path)
    tokenizer = dict.tokenizer
    expected = tokenizer.tokenize(DOCUMENT).size
    pooled = ObjectSpace.memsize_of(tokenizer)
    interrupted = 0

    growth = resident_growth do
      100.times do
        started = Queue.new
        thread = Thread.new do
          started << true
          loop { tokenizer.tokenize(DOCUMENT) }
        rescue Interruption
          interrupted += 1
        end
        started.pop
        sleep 0.005
        thread.raise(Interruption)
        thread.join
      end
    end

    assert_equal 100, interrupted
    assert_equal pooled, ObjectSpace.memsize_of(tokenizer), "the analyzer went back to the pool every time"
    assert_operator growth, :<, 600, "100 interrupted calls grew resident memory by #{growth} MB"
    assert_equal expected, tokenizer.tokenize(DOCUMENT).size
  end

  def test_timeouts_and_kills_leave_the_tokenizer_whole
    tokenizer = Kabosu::Dictionary.new(system_dict: @path).tokenizer
    expected = tokenizer.tokenize(DOCUMENT).size
    pooled = ObjectSpace.memsize_of(tokenizer)

    10.times do
      assert_raises(Timeout::Error) { Timeout.timeout(0.005) { loop { tokenizer.tokenize(DOCUMENT) } } }
      assert_raises(Timeout::Error) { Timeout.timeout(0.005) { loop { tokenizer.tokenize_batch([DOCUMENT, TEXT]) } } }
      thread = Thread.new { loop { tokenizer.tokenize(DOCUMENT) } }
      sleep 0.005
      thread.kill.join
    end

    # One large analyzer for the documents, one small one for TEXT.
    assert_operator ObjectSpace.memsize_of(tokenizer), :>=, pooled
    assert_operator ObjectSpace.memsize_of(tokenizer), :<, pooled + 1_000_000
    assert_equal expected, tokenizer.tokenize(DOCUMENT).size
  end

  # A batch takes the GVL back every 64 KB of text, so an interrupt does not
  # wait for the rest of it.
  def test_a_batch_can_be_interrupted_part_way
    tokenizer = Kabosu::Dictionary.new(system_dict: @path).tokenizer
    batch = [DOCUMENT] * 150
    whole = elapsed { tokenizer.tokenize_batch(batch) }
    cut_short = elapsed do
      assert_raises(Timeout::Error) { Timeout.timeout(whole / 50) { tokenizer.tokenize_batch(batch) } }
    end

    assert_operator cut_short, :<, whole / 2, "the batch ran on for #{cut_short}s of #{whole}s after its timeout"
  end

  # Input over the limit is refused before it is copied anywhere: a failed
  # call with a 100 MB String used to leave 100 MB in the pooled analyzer.
  def test_oversized_input_is_not_retained
    tokenizers = Array.new(5) { Kabosu::Dictionary.new(system_dict: @path).tokenizer }
    tokenizers.each { |tokenizer| tokenizer.tokenize(TEXT) }
    pooled = tokenizers.map { |tokenizer| ObjectSpace.memsize_of(tokenizer) }
    huge = "あ" * 10_000_000

    growth = resident_growth do
      tokenizers.each do |tokenizer|
        assert_raises(Kabosu::TokenizationError) { tokenizer.tokenize(huge) }
        assert_raises(Kabosu::TokenizationError) { tokenizer.tokenize_batch([TEXT, huge]) }
      end
    end

    assert_equal(pooled, tokenizers.map { |tokenizer| ObjectSpace.memsize_of(tokenizer) })
    assert_operator growth, :<, 60, "refused 30 MB inputs grew resident memory by #{growth} MB"
    assert_raises(Kabosu::TokenizationError) { tokenizers.first.tokenize(("あ" * 20_000).encode("UTF-16LE")) }
  end

  # An analyzer's lattice grows with the longest input it has seen: about
  # 11 MB after a 45 KB document.
  def test_an_analyzer_is_reported_by_the_longest_input_it_has_seen
    tokenizer = Kabosu::Dictionary.new(system_dict: @path).tokenizer
    tokenizer.tokenize(TEXT)
    small = ObjectSpace.memsize_of(tokenizer)
    tokenizer.tokenize(DOCUMENT)
    large = ObjectSpace.memsize_of(tokenizer) - small

    assert_operator small, :<, 200_000
    assert_operator large, :>, 5_000_000
  end

  private

  def elapsed
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
  end

  def native(list)
    list.instance_variable_get(:@native)
  end

  def resident_mb
    `ps -o rss= -p #{Process.pid}`.to_i / 1024
  rescue SystemCallError
    0
  end

  def resident_growth
    # Warm up first so one-off costs (page cache, allocator arenas) are not
    # counted as growth.
    Kabosu::Dictionary.new(system_dict: @path).create.tokenize(TEXT)
    GC.start
    before = resident_mb
    yield
    GC.start
    resident_mb - before
  end
end
