#!/usr/bin/env python3
"""VA benchmark suite: the 2026-12-29 performance-audit benchmarks,
kept in the repo so regressions are measurable.

Usage:
    python3 bench/run.py [runtime|compile|io|lsp|all] [--quick]
                         [--json PATH] [--only SUBSTRING]

Build the compiler first (dune build), or point VA_BIN at a va
binary. C baselines use clang -O2 (CLANG overrides). Everything
runs sequentially; each number is the median of repeated runs
after one warmup, with VA and C outputs verified identical where
both exist. Results print as a table and optionally as JSON.

This is deliberately not part of `dune runtest`: a full run takes
minutes. --quick runs a representative subset with fewer repeats.
"""
import argparse
import json
import os
import pathlib
import statistics
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
BENCH = ROOT / "bench"
BIN = BENCH / "bin"
VA = os.environ.get("VA_BIN") or str(ROOT / "_build/default/src/main.exe")
CLANG = os.environ.get("CLANG") or "clang"

# (name, va source, c source or None, repeats, devnull, c extra args)
# C baselines that clang would optimize away (malloc/free pairs,
# repeated memset, strcmp of equal buffers) use the opaque
# function-pointer variants, as in the audit reruns.
RUNTIME = [
    ("mix_xorshift_200m", "mix.va", "mix.c", 3, False, None),
    ("fib35_recursive", "fib.va", "fib.c", 5, False, None),
    ("call_loop_100m", "call.va", "call.c", 3, False, None),
    ("method_call_100m", "method.va", "call.c", 3, False, None),
    ("closure_call_100m", "closure.va", "call.c", 3, False, None),
    ("closure_capture_100m", "closure_cap.va", "closure_cap.c", 3, False, None),
    ("defer_loop_50m", "defer.va", "defer.c", 3, False, None),
    ("errunion_loop_100m", "errunion.va", "errunion.c", 3, False, None),
    ("optional_loop_100m", "optional.va", "optional.c", 3, False, None),
    ("struct_copy_64b_20m", "structcopy.va", "structcopy.c", 3, False, None),
    ("slice_sum_1024x200k", "slice_sum.va", "slice_sum.c", 3, False, None),
    ("slice_map_1024x200k", "slice_map.va", "slice_map.c", 3, False, None),
    ("memcpy_64k_x20k", "memcpy.va", "memcpy.c", 3, False, None),
    ("memset_64k_x20k", "memset.va", "memset2.c", 3, False, None),
    ("float_math_2m", "floatmath.va", "floatmath.c", 3, False, ["-lm"]),
    ("utf8_validate_64k_x2k", "utf8.va", "utf8.c", 3, False, None),
    ("str_eql_4k_x200k", "strcmp_va.va", "strcmp2.c", 3, False, None),
    ("string_concat_100k", "concat.va", "concat.c", 5, False, None),
    ("fmt_buf_print_1m", "fmtbuf.va", "fmtbuf.c", 3, False, None),
    ("iface_writer_sink_1m", "iface.va", None, 3, False, None),
    ("gpa_churn_500k", "gpa_churn.va", "malloc_churn2.c", 3, False, None),
    ("arena_churn_500k", "arena_churn.va", "malloc_churn2.c", 3, False, None),
    ("fixed_churn_500k", "fixed_churn.va", "malloc_churn2.c", 3, False, None),
    ("list_push_10m", "list_push.va", "list_push.c", 3, False, None),
    ("map_1m_insert_lookup", "map_va.va", "map_c.c", 3, False, None),
    ("simd_dot_1m_x200", "simd_dot.va", "simd_dot.c", 9, False, None),
    ("simd_saxpy_1m_x200", "simd_saxpy.va", "simd_saxpy.c", 9, False, None),
    ("simd_count_1m_x200", "simd_count.va", "simd_count.c", 9, False, None),
    ("simd_mat4_2m", "simd_mat4.va", "simd_mat4.c", 9, False, None),
    ("startup_bare", "bare.va", None, 30, False, None),
    ("startup_hello", "hello.va", None, 30, True, None),
]
DEBUG_TOO = {"mix_xorshift_200m", "fib35_recursive", "call_loop_100m",
             "slice_sum_1024x200k"}
QUICK = {"mix_xorshift_200m", "fib35_recursive", "call_loop_100m",
         "slice_sum_1024x200k", "memcpy_64k_x20k", "gpa_churn_500k",
         "float_math_2m", "map_1m_insert_lookup", "startup_hello"}

IO = [
    ("println_100k_devnull", "println_va.va", "printf_c.c", 3, True, None),
    ("fileio_64mb", "fileio.va", "fileio.c", 3, False, None),
    ("spawn_join_1000", "spawn_join.va", "spawn_join.c", 5, False, ["-pthread"]),
    ("scope_spawn_join_1000", "scope_va.va", "spawn_join.c", 5, False, ["-pthread"]),
    ("par1_50m", "par1.va", "par1.c", 3, False, ["-pthread"]),
    ("par2_2x50m", "par2.va", "par2.c", 3, False, ["-pthread"]),
    ("par4_4x50m", "par4.va", "par4.c", 3, False, ["-pthread"]),
]


def run(cmd, devnull=False, timeout=300):
    kw = {"cwd": BENCH, "timeout": timeout}
    if devnull:
        kw.update(stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    else:
        kw.update(capture_output=True, text=True)
    return subprocess.run(cmd, **kw)


def time_cmd(cmd, n=3, devnull=False):
    """Warmup plus n timed runs; median/min/all in ms and stdout."""
    r = run(cmd, devnull=devnull)
    out = "" if devnull else (r.stdout or "").strip()
    if r.returncode not in (0, 42):
        return {"error": f"exit {r.returncode}",
                "stderr": ("" if devnull else (r.stderr or ""))[-500:],
                "stdout": out}
    ts = []
    for _ in range(n):
        t = time.perf_counter()
        run(cmd, devnull=devnull)
        ts.append((time.perf_counter() - t) * 1000)
    return {"median_ms": round(statistics.median(ts), 2),
            "min_ms": round(min(ts), 2),
            "runs_ms": [round(x, 2) for x in ts], "stdout": out}


def compile_va(src, mode, outname):
    cmd = [VA, "build", src, "-o", str(BIN / outname)]
    if mode != "debug":
        cmd.insert(3, f"--{mode}")
    r = run(cmd)
    if r.returncode != 0:
        return None, (r.stderr or r.stdout or "")[-800:]
    return str(BIN / outname), None


def compile_c(src, outname, extra=None):
    r = run([CLANG, "-O2", src, "-o", str(BIN / outname)] + (extra or []))
    if r.returncode != 0:
        return None, (r.stderr or "")[-800:]
    return str(BIN / outname), None


def bench_one(name, vsrc, csrc, n, devnull, cextra, modes):
    entry = {}
    for mode in modes:
        exe, err = compile_va(vsrc, mode, f"{name}-{mode}")
        if err:
            entry[mode] = {"compile_error": err}
            print(f"  VA compile FAIL {mode}: {err[:160]}", flush=True)
            continue
        entry[mode] = time_cmd([exe], n=n, devnull=devnull)
        entry[mode]["binary_bytes"] = os.path.getsize(exe)
        print(f"  va {mode}: {entry[mode].get('median_ms')} ms "
              f"({entry[mode]['binary_bytes']} B)", flush=True)
    if csrc:
        exe, err = compile_c(csrc, f"{name}-c", cextra)
        if err:
            entry["c_o2"] = {"compile_error": err}
        else:
            entry["c_o2"] = time_cmd([exe], n=n, devnull=devnull)
            entry["c_o2"]["binary_bytes"] = os.path.getsize(exe)
            print(f"  c -O2: {entry['c_o2'].get('median_ms')} ms "
                  f"({entry['c_o2']['binary_bytes']} B)", flush=True)
        if not devnull:
            va_out = entry.get("release-fast", {}).get("stdout")
            c_out = entry.get("c_o2", {}).get("stdout")
            match = va_out == c_out
            if not match:
                # Float formatting may differ in trailing zeros only.
                try:
                    match = abs(float(va_out) - float(c_out)) < 1e-6
                except (TypeError, ValueError):
                    match = False
            entry["outputs_match"] = match
            if not match:
                print(f"  OUTPUT MISMATCH va={va_out!r} c={c_out!r}",
                      flush=True)
    return entry


def phase_runtime(results, quick, only):
    for name, vsrc, csrc, n, devnull, cextra in RUNTIME:
        if only and only not in name:
            continue
        if quick and name not in QUICK:
            continue
        print(f"== {name}", flush=True)
        modes = ["release-fast", "release-safe"]
        if name in DEBUG_TOO:
            modes.append("debug")
        results["runtime"][name] = bench_one(
            name, vsrc, csrc, 2 if quick else n, devnull, cextra, modes)


def phase_io(results, quick, only):
    for name, vsrc, csrc, n, devnull, cextra in IO:
        if only and only not in name:
            continue
        if quick and name not in ("println_100k_devnull", "spawn_join_1000"):
            continue
        print(f"== {name}", flush=True)
        results["io"][name] = bench_one(
            name, vsrc, csrc, 2 if quick else n, devnull, cextra,
            ["release-fast"])


def time_compile(cmd, n=3):
    return time_cmd(cmd, n=n, devnull=True)


def phase_compile(results, quick, only):
    c = results["compile"]
    reps = 3 if quick else 5
    for label, src in [("bare", "bare.va"), ("hello", "hello.va"),
                       ("fib", "fib.va")]:
        if only and only not in label:
            continue
        for mode in ["debug", "release-safe", "release-fast",
                     "release-small"]:
            out = str(BIN / f"ct-{label}-{mode}")
            cmd = [VA, "build", src, "-o", out]
            if mode != "debug":
                cmd.insert(3, f"--{mode}")
            # The object cache would hide backend cost on repeats;
            # compile timings measure a cold backend.
            env = dict(os.environ, VA_NO_CACHE="1")
            res = time_cmd_env(cmd, n=reps, env=env)
            if os.path.exists(out):
                res["binary_bytes"] = os.path.getsize(out)
            c[f"build_{label}_{mode}"] = res
            print(f"build {label} {mode}: {res.get('median_ms')} ms "
                  f"({res.get('binary_bytes')} B)", flush=True)
        c[f"check_{label}"] = time_compile([VA, "check", src], n=reps)
        print(f"check {label}: {c[f'check_{label}'].get('median_ms')} ms",
              flush=True)
    if only:
        return
    c["build_fib_c_o2"] = time_compile(
        [CLANG, "-O2", "fib.c", "-o", str(BIN / "ct-fib-c")], n=reps)
    print(f"build fib c -O2: {c['build_fib_c_o2'].get('median_ms')} ms",
          flush=True)
    pkgs = ["mem", "heap", "collections", "io", "fmt", "math", "time",
            "string", "testing", "fs", "os", "process", "thread",
            "backdrop"]
    for p in pkgs:
        if quick and p not in ("fmt", "heap", "collections"):
            continue
        src = f"import_{p}.va"
        c[f"import_{p}_check"] = time_compile([VA, "check", src], n=3)
        c[f"import_{p}_build"] = time_compile(
            [VA, "build", src, "-o", str(BIN / f"ct-import-{p}")], n=3)
        print(f"import {p}: check {c[f'import_{p}_check'].get('median_ms')} "
              f"build {c[f'import_{p}_build'].get('median_ms')}", flush=True)
    for n in (10, 50, 200, 1000):
        if quick and n not in (10, 1000):
            continue
        c[f"scale_fn{n}_check"] = time_compile(
            [VA, "check", f"scale_fn{n}.va"], n=3)
        c[f"scale_fn{n}_build_fast"] = time_compile(
            [VA, "build", f"scale_fn{n}.va", "--release-fast", "-o",
             str(BIN / f"ct-fn{n}")], n=3)
        c[f"scale_fn{n}_c_o2"] = time_compile(
            [CLANG, "-O2", f"scale_fn{n}.c", "-o", str(BIN / f"ct-fn{n}-c")],
            n=3)
        print(f"fn{n}: check {c[f'scale_fn{n}_check'].get('median_ms')} "
              f"build {c[f'scale_fn{n}_build_fast'].get('median_ms')} "
              f"c {c[f'scale_fn{n}_c_o2'].get('median_ms')}", flush=True)
    for m in (5, 20):
        src = f"scale_mod{m}/main.va"
        c[f"scale_mod{m}_check"] = time_compile([VA, "check", src], n=3)
        c[f"scale_mod{m}_build_fast"] = time_compile(
            [VA, "build", src, "--release-fast", "-o", str(BIN / f"ct-mod{m}")],
            n=3)
        print(f"mod{m}: check {c[f'scale_mod{m}_check'].get('median_ms')} "
              f"build {c[f'scale_mod{m}_build_fast'].get('median_ms')}",
              flush=True)
    for n in (10, 50, 100):
        c[f"scale_gen{n}_check"] = time_compile(
            [VA, "check", f"scale_gen{n}.va"], n=3)
        c[f"scale_gen{n}_build_fast"] = time_compile(
            [VA, "build", f"scale_gen{n}.va", "--release-fast", "-o",
             str(BIN / f"ct-gen{n}")], n=3)
        print(f"gen{n}: check {c[f'scale_gen{n}_check'].get('median_ms')} "
              f"build {c[f'scale_gen{n}_build_fast'].get('median_ms')}",
              flush=True)
    c["bigfile_check"] = time_compile([VA, "check", "bigfile.va"], n=3)
    c["bigfile_build_fast"] = time_compile(
        [VA, "build", "bigfile.va", "--release-fast", "-o",
         str(BIN / "ct-bigfile")], n=3)
    print(f"bigfile: check {c['bigfile_check'].get('median_ms')} "
          f"build {c['bigfile_build_fast'].get('median_ms')}", flush=True)


def time_cmd_env(cmd, n, env):
    r = subprocess.run(cmd, cwd=BENCH, env=env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if r.returncode not in (0, 42):
        return {"error": f"exit {r.returncode}"}
    ts = []
    for _ in range(n):
        t = time.perf_counter()
        subprocess.run(cmd, cwd=BENCH, env=env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        ts.append((time.perf_counter() - t) * 1000)
    return {"median_ms": round(statistics.median(ts), 2),
            "min_ms": round(min(ts), 2),
            "runs_ms": [round(x, 2) for x in ts]}


def phase_lsp(results, quick, only):
    """Real LSP session over stdio: initialize, open the 5,606-line
    file, wait for diagnostics, then measure a warm edit."""
    text = (BENCH / "bigfile.va").read_text()
    uri = "file://" + str(BENCH / "bigfile.va")
    trials = []
    for trial in range(2 if quick else 3):
        p = subprocess.Popen([VA, "lsp"], stdin=subprocess.PIPE,
                             stdout=subprocess.PIPE, cwd=BENCH)

        def send(obj):
            b = json.dumps(obj).encode()
            p.stdin.write(b"Content-Length: %d\r\n\r\n" % len(b) + b)
            p.stdin.flush()

        def read():
            n = 0
            while True:
                line = p.stdout.readline().strip()
                if not line:
                    break
                if line.lower().startswith(b"content-length:"):
                    n = int(line.split(b":")[1])
            return json.loads(p.stdout.read(n))

        def wait_diag():
            while True:
                m = read()
                if m.get("method") == "textDocument/publishDiagnostics":
                    return m["params"]["diagnostics"]

        t = time.perf_counter()
        send({"jsonrpc": "2.0", "id": 1, "method": "initialize",
              "params": {"rootUri": "file://" + str(BENCH),
                         "capabilities": {}}})
        while read().get("id") != 1:
            pass
        init_ms = (time.perf_counter() - t) * 1000
        send({"jsonrpc": "2.0", "method": "initialized", "params": {}})
        t = time.perf_counter()
        send({"jsonrpc": "2.0", "method": "textDocument/didOpen",
              "params": {"textDocument": {"uri": uri, "languageId": "va",
                                          "version": 1, "text": text}}})
        diags = wait_diag()
        cold_ms = (time.perf_counter() - t) * 1000
        edited = text.replace("const y = x * 2 + 0",
                              "const y = x * 2 + 7", 1)
        t = time.perf_counter()
        send({"jsonrpc": "2.0", "method": "textDocument/didChange",
              "params": {"textDocument": {"uri": uri, "version": 2},
                         "contentChanges": [{"text": edited}]}})
        wait_diag()
        warm_ms = (time.perf_counter() - t) * 1000
        trials.append({"initialize_ms": round(init_ms, 1),
                       "cold_diag_ms": round(cold_ms, 1),
                       "warm_edit_diag_ms": round(warm_ms, 1),
                       "diagnostics": len(diags)})
        print(f"lsp trial {trial}: {trials[-1]}", flush=True)
        send({"jsonrpc": "2.0", "id": 9, "method": "shutdown",
              "params": None})
        p.stdin.close()
        p.wait(timeout=10)
    results["lsp"] = {
        "trials": trials,
        "initialize_median_ms": statistics.median(
            t["initialize_ms"] for t in trials),
        "cold_diag_median_ms": statistics.median(
            t["cold_diag_ms"] for t in trials),
        "warm_edit_diag_median_ms": statistics.median(
            t["warm_edit_diag_ms"] for t in trials),
    }


def print_table(results):
    rows = []
    for section in ("runtime", "io"):
        for name, e in results[section].items():
            def med(mode):
                v = e.get(mode, {}).get("median_ms")
                return f"{v:.1f}" if isinstance(v, (int, float)) else "-"
            fast = e.get("release-fast", {}).get("median_ms")
            c = e.get("c_o2", {}).get("median_ms")
            ratio = f"{fast / c:.2f}x" if fast and c else "-"
            rows.append((name, med("release-fast"), med("release-safe"),
                         med("debug"), med("c_o2"), ratio))
    if rows:
        print("\n| Benchmark | VA fast | VA safe | VA debug | C -O2 | Ratio |")
        print("| --- | ---: | ---: | ---: | ---: | ---: |")
        for r in rows:
            print("| " + " | ".join(r) + " |")
    if results["compile"]:
        print("\nCompile (median ms):")
        for k, v in results["compile"].items():
            print(f"  {k}: {v.get('median_ms')}"
                  + (f" ({v['binary_bytes']} B)"
                     if v.get("binary_bytes") else ""))
    if results["lsp"]:
        print(f"\nLSP: {results['lsp']}")


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("phase", nargs="?", default="all",
                    choices=["runtime", "compile", "io", "lsp", "all"])
    ap.add_argument("--quick", action="store_true")
    ap.add_argument("--json", metavar="PATH")
    ap.add_argument("--only", metavar="SUBSTRING")
    args = ap.parse_args()
    if not pathlib.Path(VA).exists():
        sys.exit(f"va binary not found at {VA}; run dune build first "
                 "or set VA_BIN")
    BIN.mkdir(exist_ok=True)
    results = {"meta": {"va": VA, "clang": CLANG, "quick": args.quick},
               "runtime": {}, "compile": {}, "io": {}, "lsp": {}}
    phases = (["runtime", "compile", "io", "lsp"]
              if args.phase == "all" else [args.phase])
    for phase in phases:
        {"runtime": phase_runtime, "compile": phase_compile,
         "io": phase_io, "lsp": phase_lsp}[phase](
            results, args.quick, args.only)
    print_table(results)
    if args.json:
        pathlib.Path(args.json).write_text(json.dumps(results, indent=2))
        print(f"\nwrote {args.json}")


if __name__ == "__main__":
    main()
