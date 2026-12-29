# VA benchmarks

The benchmark suite from the 2026-12-29 performance audit, kept in
the repo so performance work is measurable before and after. VA
sources sit beside the C baselines they are compared against;
`bigfile.va` is the generated 5,606-line file used for compile-time
and LSP diagnostics measurements, and `scale_*` sources cover
function, module, and generic-instantiation scaling.

## Running

Build the compiler first, then run one command:

```sh
dune build
python3 bench/run.py            # everything: runtime, compile, io, lsp
python3 bench/run.py runtime    # one phase
python3 bench/run.py --quick    # representative subset, fewer repeats
python3 bench/run.py runtime --only fib
python3 bench/run.py all --json bench/results.json
```

`VA_BIN` points at a different `va` binary, `CLANG` at a different
C compiler for the `-O2` baselines. Binaries land in `bench/bin/`
(gitignored). The suite is deliberately not part of `dune runtest`:
a full run takes minutes, and timings on a loaded machine mislead.

## Reading the numbers

Everything runs sequentially. Each figure is the median of repeated
runs after one warmup, and VA and C outputs are verified identical
where both exist (a mismatch prints loudly). Ratios between VA
release-fast and C measured back to back are the reliable signal;
absolute times move with machine load.

C baselines clang would optimize away entirely (malloc/free pairs,
repeated `memset` of one buffer, `strcmp` of provably equal
buffers) use opaque function-pointer variants (`malloc_churn2.c`,
`memset2.c`, `strcmp2.c`) so the work actually happens.

Compile timings set `VA_NO_CACHE=1` for build rows so the object
cache does not hide backend cost; check rows have no backend.
The LSP phase speaks real LSP over stdio: initialize, open
`bigfile.va`, wait for `publishDiagnostics`, then time a warm edit.

`RESULTS.md` records the latest full run and how it compares with
the audit baseline. Update it when a performance slice lands, with
the machine conditions noted.
