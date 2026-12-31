#!/usr/bin/env python3
"""Generate stdlib/math/PORT_MANIFEST.md from the pinned upstream tree.

Usage: python3 tools/gen_libm_manifest.py <upstream-libm-src-dir>

Upstream is compiler-builtins libm pinned at
ff60a335aed2146fe2c33c4af4a6a235024cb697. Regeneration preserves the
status/deviations/tests columns of the existing manifest, keyed by
upstream path, so the manifest stays the auditable record of the port.
"""

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
MANIFEST = ROOT / "stdlib" / "math" / "PORT_MANIFEST.md"
PIN = "ff60a335aed2146fe2c33c4af4a6a235024cb697"

# VA groups ported functions into family files; the manifest maps
# each upstream file to the family file that contains it.
FAMILY = {}
for _fam, _names in {
    "basic": "fabs copysign fdim fmin fmax fminimum fmaximum fminimum_num fmaximum_num nextafter",
    "rounding": "trunc floor ceil round rint roundeven",
    "exponent": "scalbn ldexp frexp modf ilogb",
    "roots": "sqrt cbrt hypot",
    "fma": "fma fma_wide",
    "remainder": "fmod remainder remquo",
    "exp": "exp exp2 exp10 expm1 exp2m1",
    "log": "log log2 log10 log1p log2p1",
    "pow": "pow",
    "trig": "sin cos tan sincos asin acos atan atan2",
    "kernels": "k_sin k_cos k_tan rem_pio2 rem_pio2_large expo2 k_expo2",
    "hyperbolic": "sinh cosh tanh asinh acosh atanh",
    "special": "erf erfc tgamma lgamma lgamma_r j0 j1 jn y0 y1 yn",
}.items():
    for _n in _names.split():
        FAMILY[_n] = _fam
        FAMILY[_n + "f"] = _fam


def public_names(mod_rs: pathlib.Path):
    text = mod_rs.read_text()
    names = []
    for m in re.finditer(r"pub use (?:self::|crate::math::)[a-z_0-9:]+::(\{[^}]+\}|[a-z_0-9]+);", text):
        g = m.group(1)
        if g.startswith("{"):
            names += [x.strip().split(" as ")[0] for x in g[1:-1].split(",") if x.strip()]
        else:
            names.append(g)
    return names


def va_destination(rel: str, f32_names: set, f64_names: set):
    """Map an upstream path to (destination, kind)."""
    parts = rel.split("/")
    stem = parts[-1][:-3]  # strip .rs
    if "arch" in parts:
        selected = {
            "math/arch/x86/sqrt.rs": ("src/roots.va", "arch selection"),
            "math/arch/x86/fma.rs": ("src/fma.va", "arch selection"),
            "math/arch/wasm32/fabs.rs": ("src/basic.va", "arch selection"),
            "math/arch/wasm32/rounding.rs": ("src/rounding.va", "arch selection"),
            "math/arch/wasm32/sqrt.rs": ("src/roots.va", "arch selection"),
        }
        if rel in selected:
            return selected[rel]
        return ("-", "excluded: arch implementation, generic path ported")
    if "relaxed" in parts:
        return ("-", "excluded: relaxed-accuracy variant, not ruled in")
    if stem.endswith("f16") or stem.endswith("f128"):
        return ("-", "excluded: f16/f128, VA has no such types (D-TYP-2)")
    if len(parts) > 2 and parts[1] == "support":
        return (f"src/support/{stem}.va", "support")
    if len(parts) > 2 and parts[1] == "generic":
        return (f"src/{FAMILY.get(stem, stem)}.va", "generic implementation + wrappers")
    if stem in f32_names:
        base = stem[:-1]
        return (f"src/{FAMILY.get(stem, base)}.va",
                f"public f32 (wrapper name {base}_f32)")
    if stem in f64_names:
        return (f"src/{FAMILY.get(stem, stem)}.va", "public f64")
    return (f"src/{FAMILY.get(stem, stem)}.va", "internal")


def existing_rows():
    rows = {}
    if MANIFEST.exists():
        for line in MANIFEST.read_text().splitlines():
            cells = [c.strip() for c in line.strip().strip("|").split("|")]
            if len(cells) == 6 and cells[0].endswith(".rs"):
                rows[cells[0]] = cells[3:]
    return rows


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    src = pathlib.Path(sys.argv[1])
    names = public_names(src / "math" / "mod.rs")
    f16 = {n for n in names if n.endswith("f16")}
    f128 = {n for n in names if n.endswith("f128")}
    rest = [n for n in names if n not in f16 and n not in f128]
    f32 = {n for n in rest if n.endswith("f") and n[:-1] in rest}
    f64 = set(rest) - f32
    old = existing_rows()
    lines = [
        "# libm port manifest",
        "",
        f"Upstream: rust-lang/compiler-builtins `libm/src`, pinned `{PIN}`.",
        "License: MIT (musl-derived algorithms; CORE-MATH functions carry",
        "their INRIA/CERN attribution in-file). VA destination is relative",
        "to `stdlib/math/`. Status: not-started, translated, reviewed,",
        "tested. Deviations must name the difference; none is silent.",
        "",
        f"Public scope: {len(rest)} f32/f64 functions "
        f"({len(f64)} f64, {len(f32)} f32). Excluded: {len(f16)} f16, "
        f"{len(f128)} f128, arch implementations not selected below, relaxed variants.",
        "",
        "| Upstream | VA destination | Kind | Status | Deviations | Tests |",
        "| --- | --- | --- | --- | --- | --- |",
    ]
    for path in sorted(src.rglob("*.rs")):
        rel = str(path.relative_to(src))
        dest, kind = va_destination(rel, f32, f64)
        status, deviations, tests = old.get(rel, ["not-started", "-", "-"])
        if kind.startswith("excluded"):
            status = "excluded"
        lines.append(f"| {rel} | {dest} | {kind} | {status} | {deviations} | {tests} |")
    MANIFEST.write_text("\n".join(lines) + "\n")
    print(f"wrote {MANIFEST} ({len(lines)} lines)")


if __name__ == "__main__":
    main()
