# D-CMP-4 — Optimization levels

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

The compiler needs to expose multiple optimization levels to users while maintaining a single codebase. Users expect familiar levels like `-O0`, `-O1`, `-O2`, `-O3`, and `-Os` to trade performance for correctness or size. The compiler must expose these levels without changing program semantics, and the levels must map to specific pass pipelines in the optimization stage.

The proposal is to adopt the standard set of optimization levels already familiar from LLVM and other compilers, with clear definitions and no semantic changes.

## Options considered

1. **Proposed levels only** — Use `-O0`, `-O1`, `-O2`, `-O3`, `-Os` as defined in the document. No custom levels, no hidden flags.
2. **Custom levels** — Define additional levels like `-Ofast` or `-Oz` with different trade-offs. Rejected: adds complexity, confuses users, and no clear benefit over standard levels.
3. **Single flag** — Use a single `--release` flag that implies one of the levels. Rejected: forces users to choose between correctness and performance, which is the wrong trade to force.

## Decision

**-O0** (no optimization, debug info on), **-O1**, **-O2** (default for release), **-O3** (aggressive), **-Os** (size). The level selects a pass pipeline; it does not change program semantics.

**Why.** Levels are a familiar interface, and users will ask for them whether or not they exist.

## Consequences

- **Easier:** Users can express performance/correctness trade-offs explicitly; tooling and documentation can target standard levels.
- **Harder:** The compiler must maintain multiple pass pipelines, which increases complexity in the optimization stage.
- **Foreclosed:** No custom or non-standard levels (e.g., `-Ofast`) are allowed; any future level would require a new decision.
- **Updates needed:** `12-compilation.md` D-CMP-4 section updated (completed); `README.md` settled table row updated (completed).

## Open questions

- Q-CMP-6: Is there a separate `nyx check` mode that only typechecks, for editors and CI? (open)
- Q-CMP-7: Incremental builds — per-module hashing vs. Salsa-style query-based (proposal: per-module hashing) — open.
- Q-CMP-8: Implementation language and bootstrap — OCaml stays for 1.0, self-hosted later (proposal: yes) — open.