# kabosu benchmark comparison

Times are medians in ms, memory in MB. Lower is better for every row except throughput (k morph/s).

| metric (kabosu) | main | round1 | round3 | main -> round3 |
|---|---:|---:|---:|---:|
| speed ms: sentences A tokenize | 366 | 308 | 298 | -18.6% |
| speed ms: sentences A surface | 545 | 369 | 356 | -34.7% |
| speed ms: sentences A fields5 | 613 | 465 | 457 | -25.3% |
| speed ms: sentences A surfaces_bulk | 412 | 327 | 316 | -23.4% |
| speed ms: sentences B tokenize | 367 | 310 | 300 | -18.1% |
| speed ms: sentences B surface | 533 | 369 | 356 | -33.2% |
| speed ms: sentences B fields5 | 630 | 462 | 461 | -26.9% |
| speed ms: sentences B surfaces_bulk | 405 | 326 | 317 | -21.8% |
| speed ms: sentences C tokenize | 346 | 301 | 290 | -16.2% |
| speed ms: sentences C surface | 526 | 361 | 348 | -33.9% |
| speed ms: sentences C fields5 | 615 | 453 | 445 | -27.6% |
| speed ms: sentences C surfaces_bulk | 394 | 316 | 309 | -21.5% |
| speed ms: chunks A tokenize | 387 | 305 | 306 | -20.9% |
| speed ms: chunks A surface | 624 | 365 | 374 | -40.0% |
| speed ms: chunks A fields5 | 626 | 483 | 477 | -23.8% |
| speed ms: chunks A surfaces_bulk | 492 | 318 | 321 | -34.8% |
| speed ms: chunks B tokenize | 372 | 306 | 307 | -17.5% |
| speed ms: chunks B surface | 634 | 369 | 370 | -41.7% |
| speed ms: chunks B fields5 | 663 | 495 | 489 | -26.2% |
| speed ms: chunks B surfaces_bulk | 508 | 321 | 320 | -37.0% |
| speed ms: chunks C tokenize | 361 | 315 | 318 | -12.1% |
| speed ms: chunks C surface | 655 | 377 | 370 | -43.5% |
| speed ms: chunks C fields5 | 684 | 489 | 490 | -28.4% |
| speed ms: chunks C surfaces_bulk | 495 | 323 | 330 | -33.2% |
| memory MB: start | 15.6 | 15.7 | 15.8 | +1.3% |
| memory MB: runtime_loaded | 22.2 | 22.5 | 22.5 | +1.1% |
| memory MB: dict_loaded | 97.5 | 98.2 | 98.3 | +0.8% |
| memory MB: first_tokenize | 97.9 | 98.6 | 98.7 | +0.8% |
| memory MB: after_1_pass | 208 | 210 | 212 | +2.1% |
| memory MB: after_5_passes | 215 | 221 | 222 | +3.5% |
| memory MB: after_soak | 223 | 221 | 221 | -0.7% |
| memory MB: holding_lists | 264 | 343 | 344 | +30.5% |
| memory MB: holding_results | 387 | 392 | 393 | +1.5% |
| memory MB: results_dropped | 379 | 384 | 385 | +1.5% |
| memory MB: process peak | 387 | 391 | 392 | +1.5% |
| objects/sentence: tokenize | 3.0 | 2.0 | 2.0 | -33.3% |
| objects/sentence: surface | 78.4 | 78.4 | 78.4 | +0.0% |
| objects/sentence: fields5 | 191 | 191 | 191 | +0.0% |
| objects/sentence: surfaces_bulk | 41.7 | 40.7 | 40.7 | -2.4% |
| churn MB: tokenizer_churn start | 146 | 142 | 142 | -2.6% |
| churn MB: tokenizer_churn end | 4121 | 368 | 253 | -93.9% |
| churn ms/iteration: tokenizer_churn | 1.4 | 0.9 | 0.9 | -32.1% |
| churn MB: dictionary_churn start | 4121 | 253 | 138 | -96.6% |
| churn MB: dictionary_churn end | 6510 | 368 | 253 | -96.1% |
| churn ms/iteration: dictionary_churn | 19.0 | 18.2 | 17.8 | -6.3% |
| threads k morph/s (best): sentences tokenize shared x1 | 568 | 691 | 719 | +26.7% |
| threads k morph/s (best): sentences tokenize per_thread x1 | 568 | 689 | 710 | +25.1% |
| threads k morph/s (best): sentences tokenize shared x2 | 1080 | 1314 | 1332 | +23.4% |
| threads k morph/s (best): sentences tokenize per_thread x2 | 1091 | 1303 | 1320 | +21.0% |
| threads k morph/s (best): sentences tokenize shared x4 | 1928 | 2220 | 2285 | +18.5% |
| threads k morph/s (best): sentences tokenize per_thread x4 | 1873 | 2198 | 2237 | +19.4% |
| threads k morph/s (best): sentences tokenize shared x8 | 2724 | 3148 | 3137 | +15.1% |
| threads k morph/s (best): sentences tokenize per_thread x8 | 2540 | 3082 | 3022 | +19.0% |
| threads k morph/s (best): sentences fields5 shared x1 | 365 | 463 | 478 | +30.8% |
| threads k morph/s (best): sentences fields5 per_thread x1 | 366 | 458 | 470 | +28.5% |
| threads k morph/s (best): sentences fields5 shared x2 | 588 | 743 | 749 | +27.4% |
| threads k morph/s (best): sentences fields5 per_thread x2 | 588 | 729 | 739 | +25.6% |
| threads k morph/s (best): sentences fields5 shared x4 | 722 | 877 | 894 | +23.8% |
| threads k morph/s (best): sentences fields5 per_thread x4 | 708 | 873 | 865 | +22.2% |
| threads k morph/s (best): sentences fields5 shared x8 | 669 | 808 | 813 | +21.6% |
| threads k morph/s (best): sentences fields5 per_thread x8 | 668 | 803 | 794 | +18.9% |
| threads k morph/s (best): chunks tokenize shared x1 | 553 | 715 | 694 | +25.5% |
| threads k morph/s (best): chunks tokenize per_thread x1 | 524 | 686 | 690 | +31.6% |
| threads k morph/s (best): chunks tokenize shared x2 | 865 | 1143 | 1162 | +34.3% |
| threads k morph/s (best): chunks tokenize per_thread x2 | 873 | 1051 | 1118 | +28.0% |
| threads k morph/s (best): chunks tokenize shared x4 | 1519 | 1857 | 1804 | +18.8% |
| threads k morph/s (best): chunks tokenize per_thread x4 | 1537 | 1652 | 1694 | +10.2% |
| threads k morph/s (best): chunks tokenize shared x8 | 2422 | 2358 | 2398 | -1.0% |
| threads k morph/s (best): chunks tokenize per_thread x8 | 2289 | 2046 | 2119 | -7.4% |
| threads k morph/s (best): chunks fields5 shared x1 | 364 | 406 | 440 | +20.7% |
| threads k morph/s (best): chunks fields5 per_thread x1 | 373 | 408 | 431 | +15.6% |
| threads k morph/s (best): chunks fields5 shared x2 | 584 | 662 | 685 | +17.2% |
| threads k morph/s (best): chunks fields5 per_thread x2 | 578 | 636 | 657 | +13.7% |
| threads k morph/s (best): chunks fields5 shared x4 | 838 | 866 | 745 | -11.2% |
| threads k morph/s (best): chunks fields5 per_thread x4 | 847 | 768 | 758 | -10.5% |
| threads k morph/s (best): chunks fields5 shared x8 | 835 | 774 | 808 | -3.2% |
| threads k morph/s (best): chunks fields5 per_thread x8 | 840 | 746 | 802 | -4.5% |
| speed ms: sentences A bulk5 | - | - | 408 | - |
| speed ms: sentences A batch | - | - | 293 | - |
| speed ms: sentences A batch_fields5 | - | - | 439 | - |
| speed ms: sentences B bulk5 | - | - | 411 | - |
| speed ms: sentences B batch | - | - | 293 | - |
| speed ms: sentences B batch_fields5 | - | - | 438 | - |
| speed ms: sentences C bulk5 | - | - | 400 | - |
| speed ms: sentences C batch | - | - | 283 | - |
| speed ms: sentences C batch_fields5 | - | - | 429 | - |
| speed ms: chunks A bulk5 | - | - | 425 | - |
| speed ms: chunks A batch | - | - | 296 | - |
| speed ms: chunks A batch_fields5 | - | - | 505 | - |
| speed ms: chunks B bulk5 | - | - | 433 | - |
| speed ms: chunks B batch | - | - | 289 | - |
| speed ms: chunks B batch_fields5 | - | - | 511 | - |
| speed ms: chunks C bulk5 | - | - | 422 | - |
| speed ms: chunks C batch | - | - | 284 | - |
| speed ms: chunks C batch_fields5 | - | - | 511 | - |
| threads k morph/s (best): sentences batch shared x1 | - | - | 724 | - |
| threads k morph/s (best): sentences batch per_thread x1 | - | - | 726 | - |
| threads k morph/s (best): sentences batch shared x2 | - | - | 1366 | - |
| threads k morph/s (best): sentences batch per_thread x2 | - | - | 1361 | - |
| threads k morph/s (best): sentences batch shared x4 | - | - | 2412 | - |
| threads k morph/s (best): sentences batch per_thread x4 | - | - | 2313 | - |
| threads k morph/s (best): sentences batch shared x8 | - | - | 3636 | - |
| threads k morph/s (best): sentences batch per_thread x8 | - | - | 3410 | - |
| threads k morph/s (best): sentences batch_fields5 shared x1 | - | - | 480 | - |
| threads k morph/s (best): sentences batch_fields5 per_thread x1 | - | - | 473 | - |
| threads k morph/s (best): sentences batch_fields5 shared x2 | - | - | 820 | - |
| threads k morph/s (best): sentences batch_fields5 per_thread x2 | - | - | 797 | - |
| threads k morph/s (best): sentences batch_fields5 shared x4 | - | - | 977 | - |
| threads k morph/s (best): sentences batch_fields5 per_thread x4 | - | - | 950 | - |
| threads k morph/s (best): sentences batch_fields5 shared x8 | - | - | 924 | - |
| threads k morph/s (best): sentences batch_fields5 per_thread x8 | - | - | 874 | - |
| threads k morph/s (best): chunks batch shared x1 | - | - | 685 | - |
| threads k morph/s (best): chunks batch per_thread x1 | - | - | 680 | - |
| threads k morph/s (best): chunks batch shared x2 | - | - | 1118 | - |
| threads k morph/s (best): chunks batch per_thread x2 | - | - | 1117 | - |
| threads k morph/s (best): chunks batch shared x4 | - | - | 1846 | - |
| threads k morph/s (best): chunks batch per_thread x4 | - | - | 1838 | - |
| threads k morph/s (best): chunks batch shared x8 | - | - | 3012 | - |
| threads k morph/s (best): chunks batch per_thread x8 | - | - | 3050 | - |
| threads k morph/s (best): chunks batch_fields5 shared x1 | - | - | 427 | - |
| threads k morph/s (best): chunks batch_fields5 per_thread x1 | - | - | 442 | - |
| threads k morph/s (best): chunks batch_fields5 shared x2 | - | - | 548 | - |
| threads k morph/s (best): chunks batch_fields5 per_thread x2 | - | - | 540 | - |
| threads k morph/s (best): chunks batch_fields5 shared x4 | - | - | 809 | - |
| threads k morph/s (best): chunks batch_fields5 per_thread x4 | - | - | 671 | - |
| threads k morph/s (best): chunks batch_fields5 shared x8 | - | - | 456 | - |
| threads k morph/s (best): chunks batch_fields5 per_thread x8 | - | - | 786 | - |
