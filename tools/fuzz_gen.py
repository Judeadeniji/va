#!/usr/bin/env python3
"""Structured fuzz: generate small deterministic VA programs whose exit
code is known by construction, compile+run each with `va run`, and
report mismatches. Usage: fuzz_gen.py VA_BINARY [COUNT] [SEED]"""
import random
import subprocess
import sys
import tempfile
import os

VA = sys.argv[1] if len(sys.argv) > 1 else "va"
COUNT = int(sys.argv[2]) if len(sys.argv) > 2 else 40
SEED = int(sys.argv[3]) if len(sys.argv) > 3 else 20261228
rng = random.Random(SEED)


def expr(depth):
    """Return (source, value) for a bounded integer expression."""
    if depth == 0 or rng.random() < 0.35:
        v = rng.randint(0, 20)
        return str(v), v
    op = rng.choice(["+", "-", "*"])
    ls, lv = expr(depth - 1)
    rs, rv = expr(depth - 1)
    v = {"+" : lv + rv, "-": lv - rv, "*": lv * rv}[op]
    if abs(v) > 100000:
        return ls, lv
    return f"({ls} {op} {rs})", v


def rem200(v):
    # VA % is truncated remainder; process exit status is value mod 256.
    r = abs(v) % 200
    if v < 0:
        r = -r
    return r & 0xFF


def program(i):
    kind = i % 5
    if kind == 0:
        src, v = expr(3)
        return f"fn main(): i32 {{\n    return {src} % 200\n}}\n", rem200(v)
    if kind == 1:
        n = rng.randint(1, 30)
        total = sum(range(n))
        return (f"fn main(): i32 {{\n    var s: i32 = 0\n"
                f"    var i: i32 = 0\n    while i < {n} {{\n"
                f"        s = s + i\n        i = i + 1\n    }}\n"
                f"    return s % 200\n}}\n"), rem200(total)
    if kind == 2:
        a, b = rng.randint(0, 50), rng.randint(0, 50)
        return (f"struct P {{ x: i32, y: i32 }}\n"
                f"fn add(p: P): i32 {{ return p.x + p.y }}\n"
                f"fn main(): i32 {{ return add(P {{ x: {a}, y: {b} }}) % 200 }}\n"), rem200(a + b)
    if kind == 3:
        n = rng.randint(0, 15)
        fib = [0, 1]
        for _ in range(n):
            fib.append(fib[-1] + fib[-2])
        return (f"fn fib(n: i32): i32 {{\n"
                f"    return if n < 2 {{ n }} else {{ fib(n - 1) + fib(n - 2) }}\n}}\n"
                f"fn main(): i32 {{ return fib({n}) % 200 }}\n"), rem200(fib[n])
    vals = [rng.randint(0, 30) for _ in range(4)]
    return (f"fn main(): i32 {{\n    const xs: [4]i32 = [{', '.join(map(str, vals))}]\n"
            f"    return (xs[0] + xs[1] + xs[2] + xs[3]) % 200\n}}\n"), rem200(sum(vals))


def main():
    failures = 0
    with tempfile.TemporaryDirectory() as tmp:
        for i in range(COUNT):
            src, expected = program(i)
            path = os.path.join(tmp, f"fuzz{i}.va")
            with open(path, "w") as f:
                f.write(src)
            r = subprocess.run([VA, "run", path], capture_output=True,
                               text=True, timeout=30)
            if r.returncode != expected:
                failures += 1
                print(f"MISMATCH case {i}: expected exit {expected}, "
                      f"got {r.returncode}\n{src}{r.stderr}")
    print(f"fuzz: {COUNT - failures}/{COUNT} matched (seed {SEED})")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
