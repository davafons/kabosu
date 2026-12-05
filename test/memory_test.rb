require_relative "test_helper"
require "kabosu"
require "objspace"

# Native memory must be owned by the Ruby object that created it and go away
# with it. These run enough churn that a per-tokenizer or per-dictionary leak
# shows up as hundreds of megabytes of resident memory, far above the bounds.
class MemoryTest < Minitest::Test
  include RequiresDictionary

  TEXT = ("東京都に住んでいる。吾輩は猫である。名前はまだ無い。" * 4).freeze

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

  private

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
