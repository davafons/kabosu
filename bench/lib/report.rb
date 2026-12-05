# frozen_string_literal: true

require_relative "support"

module Bench
  # Renders one results hash (as written by bench/run) to markdown.
  class Report
    WORKLOAD_LABELS = {
      "tokenize" => "tokenize only",
      "surface" => "+ surface",
      "fields5" => "+ 5 fields",
      "surfaces_bulk" => "+ surfaces (bulk reader)",
      "bulk5" => "+ 5 fields (bulk readers)",
      "batch" => "tokenize_batch, tokenize only",
      "batch_fields5" => "tokenize_batch, + 5 fields"
    }.freeze
    CORPUS_LABELS = { "sentences" => "per sentence", "chunks" => "large documents" }.freeze
    PHASES = {
      "start" => "process start",
      "runtime_loaded" => "library + corpus loaded",
      "dict_loaded" => "dictionary loaded",
      "first_tokenize" => "tokenizer created, first tokenize",
      "after_1_pass" => "after 1 pass over the corpus",
      "after_5_passes" => "after 5 passes, GC",
      "after_soak" => "after the soak, GC (steady state)",
      "holding_lists" => "holding every result list",
      "holding_results" => "holding every list + morpheme, 5 fields read",
      "results_dropped" => "results dropped, GC (retained)"
    }.freeze

    def initialize(data)
      @data = data
      @meta = data.fetch("meta")
    end

    def to_markdown
      [header, sanity, speed, memory, churn, threads].compact.join("\n\n") << "\n"
    end

    private

    def suite(name) = @data[name] || []
    def impls(name) = suite(name).map { _1["impl"] }

    def table(head, rows)
      ["| #{head.join(" | ")} |", "|#{head.each_index.map { _1.zero? ? "---" : "---:" }.join("|")}|",
       *rows.map { "| #{_1.join(" | ")} |" }].join("\n")
    end

    def ms(times)
      return "-" unless times&.any?

      format("%.0f ms (%.0f-%.0f)", Bench.median(times) * 1000, times.min * 1000, times.max * 1000)
    end

    # Ratio of medians, with the ratio of best times next to it: on a busy
    # machine the minimum is the less disturbed of the two.
    def ratio(times, base)
      return "-" unless times&.any? && base&.any?

      format("%.2fx (best %.2fx)", Bench.median(times) / Bench.median(base), times.min / base.min)
    end

    def mb(value) = value ? format("%.0f MB", value) : "-"

    def header
      m = @meta
      lines = [
        "# kabosu benchmark results: #{m["label"]}",
        "",
        "- Date: #{m["date"]}",
        "- Machine: #{m["cpu"]}, #{m["cores"]} cores, #{m["os"]}",
        "- Load average when the run started: #{m["load_average"]} (see caveats in bench/README.md)",
        "- kabosu: #{m["kabosu_version"]}, revision `#{m["revision"].to_s.empty? ? "n/a" : m["revision"]}`, " \
        "extension sha256 `#{m["build"] || "n/a"}`, lib `#{m["kabosu_lib"]}`",
        "- Ruby: #{m["ruby"]}",
        "- YJIT: #{m["yjit_available"] ? "measured as `kabosu+yjit`" : "not available in this Ruby build, not measured"}",
        "- Python: #{m["python"] || "not available, SudachiPy skipped"}",
        "- Rust: #{m["rustc"]}, sudachi.rs v0.7.0 (same tag as the extension)",
        ("- Processes repeated because the machine suspended while they ran: #{m["reruns"].join(", ")}" if m["reruns"]&.any?),
        "- Dictionary: `#{m["dict"]}` (#{m["dict_bytes"].to_i / 1_000_000} MB)",
        "- Config: `#{m["config"]}`",
        "- Corpus: #{m["corpus"]}: #{m["sentences"]} sentences, #{m["chunks"]} large-document chunks, #{m["chars"]} characters",
        "- Timing: #{m["rounds"]} interleaved rounds per implementation, each #{m["warmup"]} warm-up + " \
        "#{m["iterations"]} measured passes per cell; cells pool all rounds and show median (min-max)"
      ]
      lines.compact.join("\n")
    end

    # ── Sanity ──

    def sanity
      return if suite("speed").empty?

      names = impls("speed")
      keys = suite("speed").flat_map { |p| p["results"].map { [_1["corpus"], _1["mode"]] } }.uniq
      rows = keys.map do |corpus, mode|
        counts = names.map { |impl| speed_cell(impl, corpus, mode, "tokenize")&.fetch("morphemes") }
        [CORPUS_LABELS[corpus], mode, *counts.map { _1 || "-" }, counts.compact.uniq.size == 1 ? "yes" : "**NO**"]
      end
      "## Sanity check: morpheme counts\n\n" \
        "Every implementation must segment the corpus into the same number of morphemes.\n\n" +
        table(["corpus", "mode", *names, "agree"], rows)
    end

    # ── Speed ──

    def speed_cell(impl, corpus, mode, workload)
      payload = suite("speed").find { _1["impl"] == impl } or return
      payload["results"].find { _1["corpus"] == corpus && _1["mode"] == mode && _1["workload"] == workload }
    end

    def speed
      return if suite("speed").empty?

      main = %w[rust sudachipy kabosu kabosu+yjit] & impls("speed")
      out = ["## Speed (single thread)",
             "Wall time for one pass over the corpus. Lower is better. `rust` is raw sudachi.rs driving a " \
             "`StatefulTokenizer` the way both bindings do; it reads fields as borrowed `&str`, so it is a floor, " \
             "not a peer."]
      CORPUS_LABELS.each do |corpus, label|
        rows = Bench::MODES.reverse.flat_map do |mode|
          %w[tokenize surface fields5].map do |workload|
            times = main.to_h { [_1, speed_cell(_1, corpus, mode, workload)&.fetch("times")] }
            [mode, WORKLOAD_LABELS[workload], *main.map { ms(times[_1]) },
             ratio(times["kabosu"], times["rust"]), ratio(times["kabosu"], times["sudachipy"])]
          end
        end
        any = speed_cell(main.first, corpus, "C", "tokenize")
        out << "### #{label.capitalize} (#{any["units"]} inputs, #{any["chars"]} chars)"
        out << table(["mode", "workload", *main, "kabosu / rust", "kabosu / sudachipy"], rows)
      end

      out << "### Throughput, mode C (from the median)"
      out << "Thousand morphemes per second / MB of UTF-8 input per second / inputs per second."
      rows = CORPUS_LABELS.flat_map do |corpus, label|
        %w[tokenize surface fields5].map do |workload|
          [label, WORKLOAD_LABELS[workload], *main.map { throughput(speed_cell(_1, corpus, "C", workload)) }]
        end
      end
      out << table(["corpus", "workload", *main], rows)

      extras = extra_speed_rows
      unless extras.empty?
        out << "### Extra lines, mode C"
        out << "`rust-stateless` is the `StatelessTokenizer` API this benchmark used to compare against. The " \
               "kabosu lines are APIs with no SudachiPy twin, listed only for builds that have them: bulk " \
               "readers on `MorphemeList`, and `Tokenizer#tokenize_batch` called with #{@meta["batch"] || 64} " \
               "texts at a time. Compare them with the matching row of the main tables."
        out << table(%w[corpus line time], extras)
      end
      out.join("\n\n")
    end

    def throughput(cell)
      return "-" unless cell

      t = Bench.median(cell["times"])
      format("%.0fk / %.2f MB / %.0f", cell["morphemes"] / t / 1000, cell["bytes"] / t / 1_000_000, cell["units"] / t)
    end

    def extra_speed_rows
      CORPUS_LABELS.flat_map do |corpus, label|
        rows = %w[tokenize surface fields5].filter_map do |workload|
          cell = speed_cell("rust-stateless", corpus, "C", workload)
          [label, "rust-stateless, #{WORKLOAD_LABELS[workload]}", ms(cell["times"])] if cell
        end
        (%w[kabosu kabosu+yjit] & impls("speed")).each do |impl|
          %w[surfaces_bulk bulk5 batch batch_fields5].each do |workload|
            cell = speed_cell(impl, corpus, "C", workload)
            rows << [label, "#{impl}, #{WORKLOAD_LABELS[workload]}", ms(cell["times"])] if cell
          end
        end
        rows
      end
    end

    # ── Memory ──

    def memory
      return if suite("memory").empty?

      names = impls("memory")
      payload = ->(impl) { suite("memory").find { _1["impl"] == impl } }
      phase = ->(impl, name) { payload[impl]["phases"].find { _1["name"] == name }&.fetch("rss_mb") }
      rows = PHASES.map { |name, label| [label, *names.map { mb(phase[_1, name]) }] }
      rows << ["**peak RSS of the process**", *names.map { "**#{mb(payload[_1]["peak_rss_mb"])}**" }]
      bare = @meta["bare_interpreter_rss_mb"] || {}
      rows << ["bare interpreter, peak RSS", *names.map { mb(bare[_1]) }]

      out = ["## Memory",
             "RSS (`ps`) at each point of one process that loads the dictionary and tokenizes the sentence corpus " \
             "in mode C reading 5 fields. The soak is #{@meta["soak_sentences"]} sentences in total. The dictionary is memory-mapped, so RSS includes whichever of its pages " \
             "have been touched; that part is shared by all three and is why RSS keeps rising after the load.",
             table(["point", *names], rows)]

      out << "### Cost of holding results"
      out << "RSS growth from keeping every result of one pass alive (#{payload[names.first]["held"]["morphemes"]} " \
             "morphemes), measured after a GC."
      held_rows = names.map do |impl|
        held = payload[impl]["held"]
        lists = held["lists_only"]
        fields = held["with_fields"]
        per = ->(h) { h ? format("%.0f B", h["rss_delta_mb"] * 1024 * 1024 / held["morphemes"]) : "-" }
        [impl, mb(lists["rss_delta_mb"]), per[lists], mb(fields&.fetch("rss_delta_mb")), per[fields],
         fields ? format("%.2f", fields["live_objects"].fdiv(held["morphemes"])) : "-"]
      end
      out << table(["implementation", "result lists only", "per morpheme", "lists + morphemes, 5 fields read",
                    "per morpheme", "live objects per morpheme"], held_rows)

      (%w[kabosu kabosu+yjit] & names).each do |impl|
        alloc = payload[impl]["allocations"] or next
        out << "### Ruby allocations per sentence (#{impl})"
        out << "Objects from `GC.stat(:total_allocated_objects)` with the GC off, over #{alloc["sentences"]} " \
               "sentences (#{format("%.1f", alloc["morphemes"].fdiv(alloc["sentences"]))} morphemes each on " \
               "average). Bytes and classes from memory_profiler when it is installed; they count the Ruby heap " \
               "only, not the Rust side."
        rows = alloc["workloads"].map do |name, w|
          [WORKLOAD_LABELS[name], format("%.1f", w["objects_per_sentence"]), format("%.2f", w["objects_per_morpheme"]),
           w["bytes_per_sentence"] ? format("%.0f", w["bytes_per_sentence"]) : "-",
           w["retained_objects"] || "-",
           (w["by_class"] || {}).map { |k, v| "#{k} #{v}" }.join(", ")]
        end
        out << table(["workload", "objects / sentence", "objects / morpheme", "bytes / sentence",
                      "retained objects", "objects / sentence by class"], rows)
      end

      if (py = payload["sudachipy"]) && (alloc = py["allocations"])
        out << "### Python allocations (sudachipy)"
        out << "CPython has no counter of objects ever allocated, so there is no direct twin of the table above. " \
               "tracemalloc over #{alloc["sentences"]} sentences: the most Python-heap bytes alive at any instant " \
               "while a pass runs and discards its results, and what is still alive after it."
        rows = alloc["workloads"].map do |name, w|
          [WORKLOAD_LABELS[name], w["traced_peak_bytes"], w["traced_retained_bytes"]]
        end
        out << table(["workload", "peak traced bytes", "retained traced bytes"], rows)
      end
      out.join("\n\n")
    end

    # ── Churn ──

    def churn
      return if suite("churn").empty?

      out = ["## Churn (leak check)",
             "RSS sampled after a full GC. A healthy implementation is flat; growth is memory that is never " \
             "returned. The text tokenized each time is the first #{suite("churn").first["text_chars"]} " \
             "characters of the corpus."]
      { "tokenizer_churn" => ["Tokenizer churn: `dict.create.tokenize(text)`", "KB / tokenizer", 1024.0],
        "dictionary_churn" => ["Dictionary churn: load + tokenize + drop", "MB / dictionary", 1.0] }
        .each do |key, (title, unit, scale)|
        first = suite("churn").first[key]
        picks = pick_samples(first["samples"])
        rows = suite("churn").map do |p|
          c = p[key]
          samples = c["samples"]
          growth = (samples.last["rss_mb"] - samples.first["rss_mb"]) * scale / c["iterations"]
          [p["impl"], *picks.map { |i| mb(samples.find { _1["iteration"] == i }&.fetch("rss_mb")) },
           format("%+.1f", growth), format("%.3f ms", c["seconds"] * 1000 / c["iterations"]), mb(p["peak_rss_mb"])]
        end
        out << "### #{title}, #{first["iterations"]} times"
        out << table(["implementation", *picks.map { "RSS @#{_1}" }, unit, "time / iteration", "process peak RSS"],
                     rows)
      end
      out << "Process peak RSS covers both scenarios, which run in the same process one after the other."
      out.join("\n\n")
    end

    def pick_samples(samples)
      iterations = samples.map { _1["iteration"] }
      [0, 0.25, 0.5, 0.75, 1].map { iterations[((iterations.size - 1) * _1).round] }.uniq
    end

    # ── Threads ──

    def thread_cell(impl, corpus, scenario, workload, threads)
      payload = suite("threads").find { _1["impl"] == impl } or return
      payload["results"].find do
        _1["corpus"] == corpus && _1["scenario"] == scenario && _1["workload"] == workload && _1["threads"] == threads
      end
    end

    def threads
      return if suite("threads").empty?

      columns = [["kabosu", "shared"], ["kabosu", "per_thread"], ["kabosu+yjit", "shared"],
                 ["kabosu+yjit", "per_thread"], ["sudachipy", "shared"], ["sudachipy", "per_thread"],
                 ["rust", "per_thread"], ["rust", "shared"]].select { |impl, _| impls("threads").include?(impl) }
      counts = suite("threads").first["results"].map { _1["threads"] }.uniq
      out = ["## Concurrency",
             "Every thread makes one full pass over the corpus in mode C, so N threads do N times the " \
             "work. Both bindings release their interpreter lock once per `tokenize` call: about every 32 " \
             "morphemes on the sentence corpus, about every 8000 on the large documents. Cells are total throughput in thousand morphemes per second: the best of " \
             "#{@meta["rounds"]} rounds x #{@meta["thread_reps"]} runs, its speed-up over that column's 1-thread " \
             "figure, and the median run in brackets. The best run is the headline here because a multi-thread " \
             "run is the first thing background load disturbs. `shared` = one " \
             "tokenizer object for all threads, `per_thread` = one each. For `rust`, `per_thread` is a " \
             "`StatefulTokenizer` per thread and `shared` is one `StatelessTokenizer`."]
      CORPUS_LABELS.each do |corpus, label|
        workloads = %w[tokenize fields5 batch batch_fields5] & suite("threads").flat_map { |p| p["results"].map { _1["workload"] } }
        workloads.each do |workload|
          rows = counts.map do |n|
            [n, *columns.map { |impl, scenario| thread_text(impl, corpus, scenario, workload, n) }]
          end
          out << "### #{label.capitalize}, #{WORKLOAD_LABELS[workload]}"
          out << table(["threads", *columns.map { |impl, scenario| "#{impl} #{scenario.tr("_", "-")}" }], rows)
        end
      end
      errors = suite("threads").flat_map { |p| p["results"].filter_map { _1["error"] && "#{p["impl"]}: #{_1["error"]}" } }
      out << "`error` cells: #{errors.uniq.join("; ")}" unless errors.empty?
      out.join("\n\n")
    end

    def thread_rate(cell, pick = :min)
      return unless cell && cell["times"]

      time = pick == :min ? cell["times"].min : Bench.median(cell["times"])
      cell["morphemes"] * cell["threads"] / time / 1000
    end

    def thread_text(impl, corpus, scenario, workload, threads)
      cell = thread_cell(impl, corpus, scenario, workload, threads)
      return "-" unless cell
      return "error" if cell["error"]

      rate = thread_rate(cell)
      base = thread_rate(thread_cell(impl, corpus, scenario, workload, 1))
      format("%.0f (%.2fx) [%.0f]", rate, rate / base, thread_rate(cell, :median))
    end
  end

  # Table of the kabosu numbers of two or more result files, in the order
  # given, with the change from the first to the last.
  class Comparison
    def initialize(*runs)
      @runs = runs
    end

    def to_markdown
      tables = @runs.map { metrics(_1) }
      rows = tables.first.filter_map do |name, value|
        values = tables.map { _1[name] }
        last = values.compact.last
        change = value.zero? || values.last.nil? ? "-" : format("%+.1f%%", (last - value) / value * 100)
        [name, *values.map { _1 ? fmt(_1) : "-" }, change]
      end
      # Metrics only later builds have (new workloads).
      (tables.drop(1).flat_map(&:keys).uniq - tables.first.keys).each do |name|
        rows << [name, *tables.map { _1[name] ? fmt(_1[name]) : "-" }, "-"]
      end
      labels = @runs.map { _1["meta"]["label"] }
      head = ["metric (kabosu)", *labels, "#{labels.first} -> #{labels.last}"]
      ["# kabosu benchmark comparison", "",
       "Times are medians in ms, memory in MB. Lower is better for every row except throughput (k morph/s).", "",
       "| #{head.join(" | ")} |", "|---|#{"---:|" * (head.size - 1)}", *rows.map { "| #{_1.join(" | ")} |" }].join("\n") << "\n"
    end

    private

    def fmt(value) = format(value.abs >= 100 ? "%.0f" : "%.1f", value)

    def metrics(data)
      out = {}
      each_metric(data) { |k, v| out[k] = v }
      out
    end

    def kabosu(data, suite) = (data[suite] || []).find { _1["impl"] == "kabosu" }

    def each_metric(data)
      if (speed = kabosu(data, "speed"))
        speed["results"].each do |r|
          yield "speed ms: #{r["corpus"]} #{r["mode"]} #{r["workload"]}", Bench.median(r["times"]) * 1000
        end
      end
      if (mem = kabosu(data, "memory"))
        mem["phases"].each { yield "memory MB: #{_1["name"]}", _1["rss_mb"] }
        yield "memory MB: process peak", mem["peak_rss_mb"] if mem["peak_rss_mb"]
        mem["allocations"]["workloads"].each { |k, w| yield "objects/sentence: #{k}", w["objects_per_sentence"] }
      end
      if (churn = kabosu(data, "churn"))
        %w[tokenizer_churn dictionary_churn].each do |key|
          yield "churn MB: #{key} start", churn[key]["samples"].first["rss_mb"]
          yield "churn MB: #{key} end", churn[key]["samples"].last["rss_mb"]
          yield "churn ms/iteration: #{key}", churn[key]["seconds"] * 1000 / churn[key]["iterations"]
        end
      end
      return unless (threads = kabosu(data, "threads"))

      threads["results"].each do |r|
        next unless r["times"]

        yield "threads k morph/s (best): #{r["corpus"]} #{r["workload"]} #{r["scenario"]} x#{r["threads"]}",
              r["morphemes"] * r["threads"] / r["times"].min / 1000
      end
    end
  end
end
