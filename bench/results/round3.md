# kabosu benchmark results: round3

- Date: 2026-12-05T14:48:08+09:00
- Machine: AMD Ryzen 7 5800X 8-Core Processor, 16 cores, Linux 7.2.11-arch1-1 x86_64
- Load average when the run started: 3.48, 2.48, 2.23 (see caveats in bench/README.md)
- kabosu: 0.7.0.1, revision `n/a`, extension sha256 `5ecad154f109`, lib `~/kabosu-bench/round3/lib`
- Ruby: ruby 4.0.2 (2026-03-17 revision d3da9fec82) +PRISM [x86_64-linux]
- YJIT: measured as `kabosu+yjit`
- Python: CPython 3.14.8 / SudachiPy 0.7.0
- Rust: rustc 1.95.0 (59807616e 2026-04-14), sudachi.rs v0.7.0 (same tag as the extension)
- Dictionary: `~/kabosu-bench/dict/sudachi-dictionary-20261015/system_core.dic` (202 MB)
- Config: `~/kabosu-bench/round3/lib/kabosu/resources/sudachi.json`
- Corpus: wagahai.txt: 6428 sentences, 25 large-document chunks, 318768 characters
- Timing: 3 interleaved rounds per implementation, each 2 warm-up + 5 measured passes per cell; cells pool all rounds and show median (min-max)

## Sanity check: morpheme counts

Every implementation must segment the corpus into the same number of morphemes.

| corpus | mode | rust | rust-stateless | sudachipy | kabosu | kabosu+yjit | agree |
|---|---:|---:|---:|---:|---:|---:|---:|
| per sentence | A | 210192 | 210192 | 210192 | 210192 | 210192 | yes |
| per sentence | B | 207566 | 207566 | 207566 | 207566 | 207566 | yes |
| per sentence | C | 207332 | 207332 | 207332 | 207332 | 207332 | yes |
| large documents | A | 210192 | 210192 | 210192 | 210192 | 210192 | yes |
| large documents | B | 207565 | 207565 | 207565 | 207565 | 207565 | yes |
| large documents | C | 207331 | 207331 | 207331 | 207331 | 207331 | yes |

## Speed (single thread)

Wall time for one pass over the corpus. Lower is better. `rust` is raw sudachi.rs driving a `StatefulTokenizer` the way both bindings do; it reads fields as borrowed `&str`, so it is a floor, not a peer.

### Per sentence (6428 inputs, 318768 chars)

| mode | workload | rust | sudachipy | kabosu | kabosu+yjit | kabosu / rust | kabosu / sudachipy |
|---|---:|---:|---:|---:|---:|---:|---:|
| C | tokenize only | 263 ms (261-274) | 264 ms (262-267) | 290 ms (281-298) | 286 ms (275-298) | 1.10x (best 1.08x) | 1.10x (best 1.07x) |
| C | + surface | 264 ms (261-279) | 306 ms (304-319) | 348 ms (339-355) | 328 ms (321-335) | 1.32x (best 1.30x) | 1.14x (best 1.12x) |
| C | + 5 fields | 302 ms (299-305) | 411 ms (409-413) | 445 ms (433-462) | 410 ms (403-416) | 1.48x (best 1.45x) | 1.08x (best 1.06x) |
| B | tokenize only | 270 ms (269-276) | 269 ms (268-278) | 300 ms (289-306) | 293 ms (284-300) | 1.11x (best 1.07x) | 1.11x (best 1.08x) |
| B | + surface | 271 ms (269-272) | 314 ms (312-321) | 356 ms (351-373) | 336 ms (326-352) | 1.31x (best 1.30x) | 1.13x (best 1.12x) |
| B | + 5 fields | 310 ms (308-318) | 418 ms (413-429) | 461 ms (447-513) | 419 ms (414-427) | 1.49x (best 1.45x) | 1.10x (best 1.08x) |
| A | tokenize only | 271 ms (269-289) | 272 ms (267-276) | 298 ms (283-316) | 298 ms (283-309) | 1.10x (best 1.05x) | 1.10x (best 1.06x) |
| A | + surface | 272 ms (269-282) | 315 ms (314-326) | 356 ms (349-362) | 340 ms (334-349) | 1.31x (best 1.30x) | 1.13x (best 1.11x) |
| A | + 5 fields | 310 ms (308-312) | 421 ms (417-426) | 457 ms (451-465) | 426 ms (419-445) | 1.48x (best 1.47x) | 1.09x (best 1.08x) |

### Large documents (25 inputs, 318768 chars)

| mode | workload | rust | sudachipy | kabosu | kabosu+yjit | kabosu / rust | kabosu / sudachipy |
|---|---:|---:|---:|---:|---:|---:|---:|
| C | tokenize only | 269 ms (267-291) | 254 ms (250-258) | 318 ms (307-323) | 319 ms (308-325) | 1.18x (best 1.15x) | 1.25x (best 1.23x) |
| C | + surface | 271 ms (267-283) | 316 ms (310-323) | 370 ms (366-394) | 357 ms (349-369) | 1.37x (best 1.37x) | 1.17x (best 1.18x) |
| C | + 5 fields | 303 ms (302-313) | 423 ms (415-462) | 490 ms (471-496) | 461 ms (440-506) | 1.62x (best 1.56x) | 1.16x (best 1.13x) |
| B | tokenize only | 283 ms (280-327) | 323 ms (285-326) | 307 ms (305-318) | 308 ms (307-324) | 1.09x (best 1.09x) | 0.95x (best 1.07x) |
| B | + surface | 288 ms (284-301) | 324 ms (319-349) | 370 ms (362-379) | 352 ms (348-355) | 1.28x (best 1.27x) | 1.14x (best 1.13x) |
| B | + 5 fields | 331 ms (325-380) | 439 ms (436-443) | 489 ms (461-498) | 464 ms (448-472) | 1.48x (best 1.42x) | 1.12x (best 1.06x) |
| A | tokenize only | 277 ms (274-342) | 340 ms (335-380) | 306 ms (298-330) | 307 ms (295-332) | 1.11x (best 1.09x) | 0.90x (best 0.89x) |
| A | + surface | 289 ms (279-294) | 327 ms (322-331) | 374 ms (368-426) | 354 ms (350-358) | 1.29x (best 1.32x) | 1.14x (best 1.14x) |
| A | + 5 fields | 334 ms (327-340) | 435 ms (432-486) | 477 ms (474-489) | 457 ms (452-469) | 1.43x (best 1.45x) | 1.10x (best 1.10x) |

### Throughput, mode C (from the median)

Thousand morphemes per second / MB of UTF-8 input per second / inputs per second.

| corpus | workload | rust | sudachipy | kabosu | kabosu+yjit |
|---|---:|---:|---:|---:|---:|
| per sentence | tokenize only | 789k / 3.64 MB / 24469 | 784k / 3.61 MB / 24306 | 715k / 3.29 MB / 22153 | 725k / 3.34 MB / 22463 |
| per sentence | + surface | 785k / 3.62 MB / 24343 | 676k / 3.12 MB / 20973 | 596k / 2.75 MB / 18471 | 633k / 2.92 MB / 19615 |
| per sentence | + 5 fields | 688k / 3.17 MB / 21316 | 505k / 2.33 MB / 15653 | 466k / 2.15 MB / 14439 | 506k / 2.33 MB / 15673 |
| large documents | tokenize only | 771k / 3.56 MB / 93 | 817k / 3.77 MB / 98 | 652k / 3.01 MB / 79 | 651k / 3.00 MB / 78 |
| large documents | + surface | 766k / 3.53 MB / 92 | 657k / 3.03 MB / 79 | 560k / 2.58 MB / 68 | 581k / 2.68 MB / 70 |
| large documents | + 5 fields | 685k / 3.16 MB / 83 | 490k / 2.26 MB / 59 | 423k / 1.95 MB / 51 | 449k / 2.07 MB / 54 |

### Extra lines, mode C

`rust-stateless` is the `StatelessTokenizer` API this benchmark used to compare against. The kabosu lines are APIs with no SudachiPy twin, listed only for builds that have them: bulk readers on `MorphemeList`, and `Tokenizer#tokenize_batch` called with 64 texts at a time. Compare them with the matching row of the main tables.

| corpus | line | time |
|---|---:|---:|
| per sentence | rust-stateless, tokenize only | 307 ms (305-318) |
| per sentence | rust-stateless, + surface | 307 ms (306-315) |
| per sentence | rust-stateless, + 5 fields | 345 ms (339-349) |
| per sentence | kabosu, + surfaces (bulk reader) | 309 ms (299-314) |
| per sentence | kabosu, + 5 fields (bulk readers) | 400 ms (393-407) |
| per sentence | kabosu, tokenize_batch, tokenize only | 283 ms (273-290) |
| per sentence | kabosu, tokenize_batch, + 5 fields | 429 ms (424-433) |
| per sentence | kabosu+yjit, + surfaces (bulk reader) | 302 ms (293-310) |
| per sentence | kabosu+yjit, + 5 fields (bulk readers) | 391 ms (385-394) |
| per sentence | kabosu+yjit, tokenize_batch, tokenize only | 281 ms (271-285) |
| per sentence | kabosu+yjit, tokenize_batch, + 5 fields | 412 ms (407-436) |
| large documents | rust-stateless, tokenize only | 303 ms (301-307) |
| large documents | rust-stateless, + surface | 304 ms (301-308) |
| large documents | rust-stateless, + 5 fields | 344 ms (340-358) |
| large documents | kabosu, + surfaces (bulk reader) | 330 ms (323-334) |
| large documents | kabosu, + 5 fields (bulk readers) | 422 ms (418-428) |
| large documents | kabosu, tokenize_batch, tokenize only | 284 ms (266-300) |
| large documents | kabosu, tokenize_batch, + 5 fields | 511 ms (432-575) |
| large documents | kabosu+yjit, + surfaces (bulk reader) | 328 ms (319-335) |
| large documents | kabosu+yjit, + 5 fields (bulk readers) | 423 ms (414-452) |
| large documents | kabosu+yjit, tokenize_batch, tokenize only | 291 ms (275-307) |
| large documents | kabosu+yjit, tokenize_batch, + 5 fields | 494 ms (391-571) |

## Memory

RSS (`ps`) at each point of one process that loads the dictionary and tokenizes the sentence corpus in mode C reading 5 fields. The soak is 1000000 sentences in total. The dictionary is memory-mapped, so RSS includes whichever of its pages have been touched; that part is shared by all three and is why RSS keeps rising after the load.

| point | rust | sudachipy | kabosu | kabosu+yjit |
|---|---:|---:|---:|---:|
| process start | 3 MB | 19 MB | 16 MB | 16 MB |
| library + corpus loaded | 4 MB | 21 MB | 22 MB | 24 MB |
| dictionary loaded | 79 MB | 95 MB | 98 MB | 100 MB |
| tokenizer created, first tokenize | 80 MB | 96 MB | 99 MB | 100 MB |
| after 1 pass over the corpus | 184 MB | 201 MB | 212 MB | 213 MB |
| after 5 passes, GC | 184 MB | 201 MB | 222 MB | 221 MB |
| after the soak, GC (steady state) | 184 MB | 201 MB | 221 MB | 222 MB |
| holding every result list | 333 MB | 336 MB | 344 MB | 346 MB |
| holding every list + morpheme, 5 fields read | - | 361 MB | 393 MB | 394 MB |
| results dropped, GC (retained) | 333 MB | 351 MB | 385 MB | 386 MB |
| **peak RSS of the process** | **332 MB** | **360 MB** | **392 MB** | **394 MB** |
| bare interpreter, peak RSS | - | 12 MB | 14 MB | 14 MB |

### Cost of holding results

RSS growth from keeping every result of one pass alive (207332 morphemes), measured after a GC.

| implementation | result lists only | per morpheme | lists + morphemes, 5 fields read | per morpheme | live objects per morpheme |
|---|---:|---:|---:|---:|---:|
| rust | 148 MB | 750 B | - | - | - |
| sudachipy | 135 MB | 685 B | 160 MB | 807 B | 1.03 |
| kabosu | 123 MB | 620 B | 171 MB | 866 B | 3.09 |
| kabosu+yjit | 123 MB | 623 B | 172 MB | 870 B | 3.09 |

### Ruby allocations per sentence (kabosu)

Objects from `GC.stat(:total_allocated_objects)` with the GC off, over 2000 sentences (37.7 morphemes each on average). Bytes and classes from memory_profiler when it is installed; they count the Ruby heap only, not the Rust side.

| workload | objects / sentence | objects / morpheme | bytes / sentence | retained objects | objects / sentence by class |
|---|---:|---:|---:|---:|---:|
| tokenize only | 2.0 | 0.05 | 20074 | 0 | Kabosu::MorphemeList 1.0, Kabosu::NativeMorphemeList 1.0 |
| + surface | 78.4 | 2.08 | 25005 | 0 | Kabosu::Morpheme 37.7, String 37.7, Array 1.0, Kabosu::MorphemeList 1.0, Kabosu::NativeMorphemeList 1.0 |
| + 5 fields | 191.5 | 5.08 | 29545 | 0 | String 150.78, Kabosu::Morpheme 37.7, Array 1.0, Kabosu::MorphemeList 1.0, Kabosu::NativeMorphemeList 1.0 |
| + surfaces (bulk reader) | 40.7 | 1.08 | 21990 | 0 | String 37.7, Array 1.0, Kabosu::MorphemeList 1.0, Kabosu::NativeMorphemeList 1.0 |

### Ruby allocations per sentence (kabosu+yjit)

Objects from `GC.stat(:total_allocated_objects)` with the GC off, over 2000 sentences (37.7 morphemes each on average). Bytes and classes from memory_profiler when it is installed; they count the Ruby heap only, not the Rust side.

| workload | objects / sentence | objects / morpheme | bytes / sentence | retained objects | objects / sentence by class |
|---|---:|---:|---:|---:|---:|
| tokenize only | 2.0 | 0.05 | 20074 | 0 | Kabosu::MorphemeList 1.0, Kabosu::NativeMorphemeList 1.0 |
| + surface | 78.4 | 2.08 | 25005 | 0 | Kabosu::Morpheme 37.7, String 37.7, Array 1.0, Kabosu::MorphemeList 1.0, Kabosu::NativeMorphemeList 1.0 |
| + 5 fields | 191.5 | 5.08 | 29545 | 0 | String 150.78, Kabosu::Morpheme 37.7, Array 1.0, Kabosu::MorphemeList 1.0, Kabosu::NativeMorphemeList 1.0 |
| + surfaces (bulk reader) | 40.7 | 1.08 | 21990 | 0 | String 37.7, Array 1.0, Kabosu::MorphemeList 1.0, Kabosu::NativeMorphemeList 1.0 |

### Python allocations (sudachipy)

CPython has no counter of objects ever allocated, so there is no direct twin of the table above. tracemalloc over 2000 sentences: the most Python-heap bytes alive at any instant while a pass runs and discards its results, and what is still alive after it.

| workload | peak traced bytes | retained traced bytes |
|---|---:|---:|
| tokenize only | 240 | 160 |
| + surface | 392 | 112 |
| + 5 fields | 392 | 112 |

## Churn (leak check)

RSS sampled after a full GC. A healthy implementation is flat; growth is memory that is never returned. The text tokenized each time is the first 1014 characters of the corpus.

### Tokenizer churn: `dict.create.tokenize(text)`, 5000 times

| implementation | RSS @0 | RSS @1250 | RSS @2500 | RSS @3750 | RSS @5000 | KB / tokenizer | time / iteration | process peak RSS |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| rust | 122 MB | 122 MB | 122 MB | 122 MB | 122 MB | +0.0 | 0.871 ms | 122 MB |
| sudachipy | 137 MB | 138 MB | 138 MB | 138 MB | 138 MB | +0.0 | 0.844 ms | 138 MB |
| kabosu | 142 MB | 253 MB | 253 MB | 253 MB | 253 MB | +22.8 | 0.947 ms | 368 MB |
| kabosu+yjit | 144 MB | 255 MB | 255 MB | 255 MB | 255 MB | +22.8 | 0.943 ms | 369 MB |

### Dictionary churn: load + tokenize + drop, 20 times

| implementation | RSS @0 | RSS @5 | RSS @10 | RSS @15 | RSS @20 | MB / dictionary | time / iteration | process peak RSS |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| rust | 8 MB | 8 MB | 8 MB | 8 MB | 8 MB | +0.0 | 17.666 ms | 122 MB |
| sudachipy | 23 MB | 23 MB | 23 MB | 23 MB | 23 MB | +0.0 | 28.578 ms | 138 MB |
| kabosu | 138 MB | 253 MB | 253 MB | 253 MB | 253 MB | +5.7 | 17.770 ms | 368 MB |
| kabosu+yjit | 140 MB | 255 MB | 255 MB | 255 MB | 255 MB | +5.7 | 17.953 ms | 369 MB |

Process peak RSS covers both scenarios, which run in the same process one after the other.

## Concurrency

Every thread makes one full pass over the corpus in mode C, so N threads do N times the work. Both bindings release their interpreter lock once per `tokenize` call: about every 32 morphemes on the sentence corpus, about every 8000 on the large documents. Cells are total throughput in thousand morphemes per second: the best of 3 rounds x 3 runs, its speed-up over that column's 1-thread figure, and the median run in brackets. The best run is the headline here because a multi-thread run is the first thing background load disturbs. `shared` = one tokenizer object for all threads, `per_thread` = one each. For `rust`, `per_thread` is a `StatefulTokenizer` per thread and `shared` is one `StatelessTokenizer`.

### Per sentence, tokenize only

| threads | kabosu shared | kabosu per-thread | kabosu+yjit shared | kabosu+yjit per-thread | sudachipy shared | sudachipy per-thread | rust per-thread | rust shared |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 719 (1.00x) [705] | 710 (1.00x) [701] | 725 (1.00x) [699] | 726 (1.00x) [711] | 774 (1.00x) [768] | 787 (1.00x) [781] | 802 (1.00x) [796] | 679 (1.00x) [675] |
| 2 | 1332 (1.85x) [1307] | 1320 (1.86x) [1314] | 1354 (1.87x) [1337] | 1329 (1.83x) [1313] | error | 1545 (1.96x) [1543] | 1597 (1.99x) [1590] | 1358 (2.00x) [1351] |
| 4 | 2285 (3.18x) [2269] | 2237 (3.15x) [2207] | 2305 (3.18x) [2265] | 2277 (3.14x) [2223] | error | 2985 (3.80x) [2977] | 3100 (3.86x) [3091] | 2706 (3.99x) [2700] |
| 8 | 3137 (4.36x) [3092] | 3022 (4.25x) [2989] | 3318 (4.58x) [3240] | 3189 (4.39x) [3140] | error | 5255 (6.68x) [5061] | 5965 (7.43x) [5958] | 5294 (7.80x) [5268] |

### Per sentence, + 5 fields

| threads | kabosu shared | kabosu per-thread | kabosu+yjit shared | kabosu+yjit per-thread | sudachipy shared | sudachipy per-thread | rust per-thread | rust shared |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 478 (1.00x) [466] | 470 (1.00x) [457] | 513 (1.00x) [504] | 507 (1.00x) [500] | 498 (1.00x) [497] | 502 (1.00x) [496] | 690 (1.00x) [687] | 597 (1.00x) [594] |
| 2 | 749 (1.57x) [742] | 739 (1.57x) [733] | 827 (1.61x) [814] | 814 (1.60x) [801] | error | 864 (1.72x) [855] | 1379 (2.00x) [1373] | 1190 (1.99x) [1185] |
| 4 | 894 (1.87x) [875] | 865 (1.84x) [851] | 1061 (2.07x) [1033] | 1024 (2.02x) [981] | error | 1075 (2.14x) [1064] | 2699 (3.91x) [2682] | 2378 (3.98x) [2370] |
| 8 | 813 (1.70x) [810] | 794 (1.69x) [788] | 937 (1.83x) [902] | 897 (1.77x) [862] | error | 1024 (2.04x) [1008] | 5201 (7.54x) [5188] | 4672 (7.83x) [4648] |

### Per sentence, tokenize_batch, tokenize only

| threads | kabosu shared | kabosu per-thread | kabosu+yjit shared | kabosu+yjit per-thread | sudachipy shared | sudachipy per-thread | rust per-thread | rust shared |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 724 (1.00x) [691] | 726 (1.00x) [714] | 745 (1.00x) [687] | 749 (1.00x) [732] | - | - | - | - |
| 2 | 1366 (1.89x) [1354] | 1361 (1.88x) [1334] | 1379 (1.85x) [1342] | 1360 (1.82x) [1340] | - | - | - | - |
| 4 | 2412 (3.33x) [2354] | 2313 (3.19x) [2292] | 2451 (3.29x) [2385] | 2354 (3.15x) [2298] | - | - | - | - |
| 8 | 3636 (5.02x) [3469] | 3410 (4.70x) [3304] | 3639 (4.88x) [3470] | 3529 (4.71x) [3352] | - | - | - | - |

### Per sentence, tokenize_batch, + 5 fields

| threads | kabosu shared | kabosu per-thread | kabosu+yjit shared | kabosu+yjit per-thread | sudachipy shared | sudachipy per-thread | rust per-thread | rust shared |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 480 (1.00x) [476] | 473 (1.00x) [468] | 503 (1.00x) [496] | 498 (1.00x) [486] | - | - | - | - |
| 2 | 820 (1.71x) [799] | 797 (1.68x) [781] | 873 (1.73x) [864] | 854 (1.71x) [848] | - | - | - | - |
| 4 | 977 (2.03x) [928] | 950 (2.01x) [930] | 1158 (2.30x) [1077] | 1131 (2.27x) [1072] | - | - | - | - |
| 8 | 924 (1.92x) [896] | 874 (1.85x) [847] | 1095 (2.18x) [1058] | 1017 (2.04x) [989] | - | - | - | - |

### Large documents, tokenize only

| threads | kabosu shared | kabosu per-thread | kabosu+yjit shared | kabosu+yjit per-thread | sudachipy shared | sudachipy per-thread | rust per-thread | rust shared |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 694 (1.00x) [679] | 690 (1.00x) [651] | 705 (1.00x) [686] | 665 (1.00x) [649] | 808 (1.00x) [805] | 780 (1.00x) [778] | 769 (1.00x) [760] | 703 (1.00x) [697] |
| 2 | 1162 (1.67x) [1093] | 1118 (1.62x) [1054] | 1177 (1.67x) [1098] | 1096 (1.65x) [1045] | error | 1296 (1.66x) [1288] | 1298 (1.69x) [1288] | 1264 (1.80x) [1254] |
| 4 | 1804 (2.60x) [1760] | 1694 (2.46x) [1624] | 1759 (2.50x) [1713] | 1646 (2.48x) [1577] | error | 2120 (2.72x) [2103] | 2177 (2.83x) [2127] | 2168 (3.08x) [2116] |
| 8 | 2398 (3.46x) [2184] | 2119 (3.07x) [1929] | 2375 (3.37x) [2211] | 2132 (3.21x) [1977] | error | 3281 (4.21x) [3253] | 3324 (4.32x) [3317] | 3087 (4.39x) [3064] |

### Large documents, + 5 fields

| threads | kabosu shared | kabosu per-thread | kabosu+yjit shared | kabosu+yjit per-thread | sudachipy shared | sudachipy per-thread | rust per-thread | rust shared |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 440 (1.00x) [419] | 431 (1.00x) [407] | 434 (1.00x) [426] | 438 (1.00x) [423] | 483 (1.00x) [480] | 479 (1.00x) [477] | 671 (1.00x) [668] | 620 (1.00x) [613] |
| 2 | 685 (1.56x) [665] | 657 (1.52x) [615] | 718 (1.66x) [685] | 670 (1.53x) [650] | error | 832 (1.74x) [821] | 1139 (1.70x) [1136] | 1117 (1.80x) [1111] |
| 4 | 745 (1.69x) [706] | 758 (1.76x) [636] | 1071 (2.47x) [911] | 899 (2.05x) [816] | error | 1130 (2.36x) [1123] | 1933 (2.88x) [1917] | 1915 (3.09x) [1892] |
| 8 | 808 (1.84x) [758] | 802 (1.86x) [720] | 981 (2.26x) [892] | 915 (2.09x) [767] | error | 1134 (2.37x) [1111] | 3007 (4.48x) [2993] | 2773 (4.48x) [2754] |

### Large documents, tokenize_batch, tokenize only

| threads | kabosu shared | kabosu per-thread | kabosu+yjit shared | kabosu+yjit per-thread | sudachipy shared | sudachipy per-thread | rust per-thread | rust shared |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 685 (1.00x) [629] | 680 (1.00x) [644] | 627 (1.00x) [604] | 705 (1.00x) [650] | - | - | - | - |
| 2 | 1118 (1.63x) [1099] | 1117 (1.64x) [1063] | 1130 (1.80x) [1107] | 1116 (1.58x) [1065] | - | - | - | - |
| 4 | 1846 (2.69x) [1804] | 1838 (2.70x) [1678] | 1949 (3.11x) [1827] | 1846 (2.62x) [1667] | - | - | - | - |
| 8 | 3012 (4.40x) [2867] | 3050 (4.49x) [2805] | 2842 (4.53x) [2637] | 2644 (3.75x) [2420] | - | - | - | - |

### Large documents, tokenize_batch, + 5 fields

| threads | kabosu shared | kabosu per-thread | kabosu+yjit shared | kabosu+yjit per-thread | sudachipy shared | sudachipy per-thread | rust per-thread | rust shared |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 427 (1.00x) [395] | 442 (1.00x) [403] | 447 (1.00x) [424] | 452 (1.00x) [410] | - | - | - | - |
| 2 | 548 (1.28x) [515] | 540 (1.22x) [471] | 637 (1.42x) [576] | 636 (1.41x) [589] | - | - | - | - |
| 4 | 809 (1.90x) [508] | 671 (1.52x) [465] | 844 (1.89x) [761] | 819 (1.81x) [743] | - | - | - | - |
| 8 | 456 (1.07x) [373] | 786 (1.78x) [350] | 917 (2.05x) [859] | 872 (1.93x) [837] | - | - | - | - |

`error` cells: sudachipy: Tokenizer is already in use. A Tokenizer instance cannot be used concurrently; create a separate Tokenizer per thread or guard calls externally
