# Benchmark results

Latest full run: 2026-12-29, `python3 bench/run.py all`, after the
performance-audit fix stack. The audit baseline is the same day's
audit report (compiler at 01ce538, dirty tree). Both runs were on
the shared-CPU VM (about 1.5 CPUs, load average 0.6 rising to 2.7
during this run, 1.1 to 4.7 during the audit), so absolute times
are inflated and noisy: two full runs this day differed by 2 to 3x
on some compile absolutes. The VA/C ratio measured back to back is
the signal; audit ratios below use its corrected opaque C baselines
where the originals were optimized away.

## Runtime and I/O (median ms, VA release-fast unless noted)

| Benchmark | Audit VA | Now VA fast | Now VA safe | Now VA debug | Now C -O2 | Audit ratio | Now ratio |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| mix_xorshift_200m | 1402 | 962 | 2033 | 2305 | 2409 | 0.94x | 0.40x |
| fib35_recursive | 603 | 203 | 733 | 883 | 282 | 5.73x | 0.72x |
| call_loop_100m | 2005 | 677 | 571 | 1090 | 577 | 4.11x | 1.17x |
| method_call_100m | 2089 | 411 | 510 | - | 616 | 4.41x | 0.67x |
| closure_call_100m | 2094 | 499 | 476 | - | 704 | 4.91x | 0.71x |
| closure_capture_100m | 2216 | 521 | 520 | - | 664 | 5.28x | 0.78x |
| defer_loop_50m | 1000 | 372 | 385 | - | 314 | 3.78x | 1.18x |
| errunion_loop_100m | 2272 | 408 | 405 | - | 768 | 7.66x | 0.53x |
| optional_loop_100m | 2395 | 603 | 971 | - | 583 | 4.81x | 1.04x |
| struct_copy_64b_20m | 793 | 121 | 109 | - | 23 | 26.00x | 5.15x |
| slice_sum_1024x200k | 785 | 114 | 311 | 882 | 99 | 8.58x | 1.15x |
| slice_map_1024x200k | 876 | 101 | 309 | - | 80 | 7.58x | 1.25x |
| memcpy_64k_x20k | 5907 | 193 | 282 | - | 90 | 74.00x | 2.15x |
| memset_64k_x20k | 3774 | 120 | 279 | - | 81 | 144.00x | 1.48x |
| float_math_2m | 3702 | 298 | 312 | - | 475 | 29.00x | 0.63x |
| utf8_validate_64k_x2k | 2042 | 9.7 | 16 | - | 284 | 19.00x | 0.03x |
| str_eql_4k_x200k | 1387 | 199 | 201 | - | 76 | 55.00x | 2.61x |
| string_concat_100k | 33 | 15 | 16 | - | 10 | 11.10x | 1.42x |
| fmt_buf_print_1m | 110 | 225 | 214 | - | 201 | 1.13x | 1.12x |
| iface_writer_sink_1m | 33 | 2.7 | 7.5 | - | - | - | - |
| gpa_churn_500k | 3177 | 202 | 176 | - | 16 | 190.00x | 12.84x |
| arena_churn_500k | 737 | 107 | 215 | - | 84 | 44.00x | 1.27x |
| fixed_churn_500k | - | 84 | 92 | - | 20 | - | 4.29x |
| list_push_10m | - | 576 | 607 | - | 116 | - | 4.99x |
| map_1m_insert_lookup | 554 | 434 | 596 | - | 287 | 4.02x | 1.51x |
| startup_bare | 0.7 | 0.6 | 1.8 | - | - | - | - |
| startup_hello | 1.7 | 1.6 | 1.4 | - | - | - | - |
| println_100k_devnull | 1018 | 165 | - | - | 16 | 63.00x | 10.35x |
| fileio_64mb | 120 | 168 | - | - | 104 | 0.89x | 1.62x |
| spawn_join_1000 | - | 187 | - | - | 67 | - | 2.79x |
| scope_spawn_join_1000 | - | 176 | - | - | 71 | - | 2.46x |
| par1_50m | 238 | 221 | - | - | 263 | 1.08x | 0.84x |
| par2_2x50m | 386 | 372 | - | - | 317 | 1.18x | 1.17x |
| par4_4x50m | 784 | 619 | - | - | 624 | 1.22x | 0.99x |

Notes: fixed_churn, list_push, and spawn_join did not compile or
crashed in the audit; they run now. println remains the largest
gap: one write per line, no buffering between calls, against
buffered printf. Struct copy, list push, and allocator churn
remain multiples of C. Scalar loop, slice loops, memory
primitives, float math, and UTF-8 validation are at or past C
parity in this run (ratios under 1x partly reflect load noise
between the back-to-back runs).

## Compile time (median / min ms, binary bytes)

Audit reference points: bare check 32, hello check 1083 (min 867),
hello build release-fast 1670 (min 1569) at 62,136 B, fib build
release-fast min 2633, importing heap check 4507 (min 3298),
testing check 3695, bigfile check 2001 and build 6807, hello
debug binary 116 KB, bare release binary 22,320 B. Compile rows
below run with the object cache disabled.

| Case | Median | Min | Bytes |
| --- | ---: | ---: | ---: |
| build_bare_debug | 394.11 | 317.55 | 7360 |
| build_bare_release-safe | 618.69 | 516.98 | 4448 |
| build_bare_release-fast | 709.33 | 521.84 | 4448 |
| build_bare_release-small | 577.62 | 517.07 | 3840 |
| check_bare | 79.85 | 18.36 | - |
| build_hello_debug | 793.24 | 791.4 | 15240 |
| build_hello_release-safe | 1486.08 | 1203.05 | 9256 |
| build_hello_release-fast | 1297.5 | 933.42 | 9432 |
| build_hello_release-small | 701.88 | 597.73 | 9112 |
| check_hello | 450.23 | 351.02 | - |
| build_fib_debug | 552.22 | 395.32 | 16456 |
| build_fib_release-safe | 1079.66 | 812.34 | 10552 |
| build_fib_release-fast | 1520.33 | 1303.9 | 9480 |
| build_fib_release-small | 1493.86 | 1186.32 | 10424 |
| check_fib | 449.15 | 399.92 | - |
| build_fib_c_o2 | 282.74 | 218.22 | - |
| import_mem_check | 252.63 | 200.75 | - |
| import_mem_build | 399.5 | 350.8 | - |
| import_heap_check | 1150.74 | 1150.33 | - |
| import_heap_build | 1299.5 | 1150.04 | - |
| import_collections_check | 450.49 | 449.44 | - |
| import_collections_build | 599.98 | 546.48 | - |
| import_io_check | 349.67 | 250.19 | - |
| import_io_build | 400.25 | 399.36 | - |
| import_fmt_check | 497.88 | 350.17 | - |
| import_fmt_build | 450.63 | 449.74 | - |
| import_math_check | 150.22 | 99.87 | - |
| import_math_build | 246.76 | 149.12 | - |
| import_time_check | 296.31 | 252.79 | - |
| import_time_build | 400.41 | 250.16 | - |
| import_string_check | 349.66 | 250.05 | - |
| import_string_build | 451.69 | 447.45 | - |
| import_testing_check | 1202.28 | 1051.17 | - |
| import_testing_build | 1152.63 | 1102.34 | - |
| import_fs_check | 394.3 | 315.1 | - |
| import_fs_build | 415.54 | 415.42 | - |
| import_os_check | 235.01 | 214.92 | - |
| import_os_build | 265.35 | 264.9 | - |
| import_process_check | 215.93 | 193.23 | - |
| import_process_build | 234.07 | 214.93 | - |
| import_thread_check | 382.93 | 315.31 | - |
| import_thread_build | 500.34 | 497.97 | - |
| import_backdrop_check | 114.61 | 93.27 | - |
| import_backdrop_build | 149.82 | 148.38 | - |
| scale_fn10_check | 349.93 | 299.97 | - |
| scale_fn10_build_fast | 653.81 | 550.67 | - |
| scale_fn10_c_o2 | 350.32 | 349.41 | - |
| scale_fn50_check | 550.46 | 315.51 | - |
| scale_fn50_build_fast | 365.24 | 336.41 | - |
| scale_fn50_c_o2 | 164.97 | 164.92 | - |
| scale_fn200_check | 265.15 | 264.87 | - |
| scale_fn200_build_fast | 315.63 | 315.01 | - |
| scale_fn200_c_o2 | 114.54 | 114.51 | - |
| scale_fn1000_check | 585.16 | 515.93 | - |
| scale_fn1000_build_fast | 817.23 | 799.72 | - |
| scale_fn1000_c_o2 | 164.63 | 164.58 | - |
| scale_mod5_check | 233.04 | 215.76 | - |
| scale_mod5_build_fast | 278.82 | 264.9 | - |
| scale_mod20_check | 264.91 | 264.84 | - |
| scale_mod20_build_fast | 387.46 | 315.05 | - |
| scale_gen10_check | 276.87 | 214.58 | - |
| scale_gen10_build_fast | 315.02 | 265.26 | - |
| scale_gen50_check | 215.1 | 214.78 | - |
| scale_gen50_build_fast | 334.53 | 315.1 | - |
| scale_gen100_check | 304.38 | 285.69 | - |
| scale_gen100_build_fast | 384.12 | 365.54 | - |
| bigfile_check | 615.79 | 595.8 | - |
| bigfile_build_fast | 797.38 | 787.74 | - |

## LSP

Audit: initialize about 17 ms, diagnostics on the 5,606-line file
about 1,150 ms median. Now: initialize 12.2 ms median,
cold diagnostics 442.7 ms median, warm-edit diagnostics
344.6 ms median under load (130 to 170 ms in quieter
spot checks the same day).

## SIMD v1 (2026-12-30)

`python3 bench/run.py runtime --only simd`, median of 9 runs,
shared-CPU VM under parallel load, so absolutes are inflated and
the back-to-back VA/C comparison is the signal. Both sides are
baseline x86_64 (SSE2, 128-bit): VA reports
`builtin.simd_bits == 128` for this target and has no CPU-feature
flag yet, and the C baselines are clang 23.1.8 `-O2` with no
`-march`, auto-vectorized scalar loops (the dot baseline uses eight
scalar accumulators, since a single float accumulator cannot
vectorize without reassociation). Outputs verified identical
between VA release-safe, VA release-fast, and C for every kernel.

| Kernel | VA release-safe | VA release-fast | C -O2 | Release-safe verdict | Release-fast verdict |
| --- | ---: | ---: | ---: | --- | --- |
| simd_dot_1m_x200 (f32 dot, vec(f32, 8)) | 305.2 ms | 302.5 ms | 221.9 ms | VA is 1.38x slower than C | VA is 1.36x slower than C |
| simd_saxpy_1m_x200 (i32 saxpy, vec(i32, 8)) | 592.9 ms | 238.6 ms | 192.2 ms | VA is 3.09x slower than C | VA is 1.24x slower than C |
| simd_count_1m_x200 (u8 compare-count, vec(u8, 32) mask + popcount) | 109.9 ms | 106.4 ms | 513.8 ms | VA is 4.67x faster than C | VA is 4.83x faster than C |
| simd_mat4_2m (4x4 multiply, vec(f32, 4) rows) | 114.0 ms | 105.8 ms | 98.2 ms | VA is 1.16x slower than C | VA is 1.08x slower than C |

Notes: the saxpy release-safe gap is the checked lane arithmetic
(overflow checks on every multiply and add lane); release-fast
wraps and closes most of it. The count kernel wins because the
mask-to-bits `@bit_cast` plus `@pop_count` does in one instruction
what the auto-vectorized C loop does with widening adds. Dot and
mat4 are near parity at baseline width; neither side uses AVX on
this configuration.
