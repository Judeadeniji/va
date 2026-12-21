# D-CMP-5 — Cross-compilation

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Nyx's compilation target is not pinned to a single machine. Users need to build
for other platforms using standard target triples, and the compiler must not
assume target-specific behavior in the type checker or HIR/MIR. This decision
locks the target model: triple-named targets, std compiled from source per
target, no prebuilt target libraries in v0, and target specifics isolated behind
a target description layer.

## Options considered

1. **Single target (host only).** Build only for the host; other targets arrive later.
   - *Pros:* Simplest; no target-description layer needed.
   - *Cons:* Loses cross-compilation support; users cannot target other platforms from day 1.
2. **Triple-named targets with per-target std from source; no prebuilt libraries.**
   - *Pros:* Cross-compilation without prebuilt matrix; version drift avoided; target naming matches ecosystem conventions.
   - *Cons:* Requires a target description layer and linker strategy; more setup for cross-targets.
3. **Prebuilt target libraries distributed with the compiler.** Avoids building std per target.
   - *Cons:* Version drift, maintenance burden, and bloat; not viable for v0.

## Decision

**Targets are named by triple** (`x86_64-linux-gnu`, `aarch64-linux-gnu`,
`x86_64-windows-msvc`). `nyx build --target` selects one. The standard library is
compiled per target from source; there are no prebuilt target libraries in v0.

**Cross-platform from day 1 (D-VIS-8).** The front end, type checker, and IR
have no target-dependent rules. Target specifics — pointer width, alignment,
endianness, calling convention, platform layer — live in a target description
that codegen and `std` read. Linux/x86-64 is the first target brought up, not a
special case in the compiler.

**Linker sub-question resolved.** `nyx build` invokes a target-matched linker
(such as `lld` or a configured `--linker`) for native host builds or when a
cross-linker is provided; otherwise it cleanly emits object files
(`--emit=obj`) with a clear diagnostic naming the missing target linker.
Unrecognized triples are rejected upfront.

**OS sysroot/CRT boundary.** `--emit=obj` works out of the box anywhere.
Producing a linked binary for a foreign target requires that target's
sysroot/SDK (e.g., `crt1.o`/`libc` for `*-linux-gnu`, Windows SDK/CRT import
libs for `x86_64-windows-msvc`).

**Integer width opacity.** `usize` and `isize` are treated as distinct integer
types rather than silently aliasing them to `u64`/`i64` on 64-bit hosts—
otherwise code that typechecks locally will break when targeting 32-bit
architectures later.

**Platform layer via typed target constants.** std reads the target
description via typed compile-time target constants (pruned in MIR/lowering)
rather than unparsed preprocessor blocks, ensuring all platform branches remain
syntax- and type-checked.

**Why.** Minimum cross-platform support from day 1 without forcing prebuilt
libraries. Separates target-specific concerns into a target description layer.

## Consequences

- **Easier:** Cross-target builds need only a target-matched linker or `--emit=obj`;
  std follows the target via source compilation.
- **Harder:** Users must have access to target sysroots/SDK to link foreign targets;
  `usize`/`isize` remain opaque, so no implicit width assumption in type checking.
- **Foreclosed:** Prebuilt target libraries in v0.
- **Updates needed:** `12-compilation.md` D-CMP-5 section updated (completed);
  `README.md` settled table rows for D-CMP-5 (completed).

## Open questions

- Q-CMP-6: Incremental builds — per-module hashing vs. Salsa-style query-based (proposal: per-module hashing) — open.
- Q-CMP-7: Implementation language and bootstrap — OCaml stays for 1.0, self-hosted later (proposal: yes) — open.
- Q-CMP-8: Separate `nyx check` mode? (proposal: open) — open.