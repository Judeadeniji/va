# D-MOD-12 — No Build Script Hook

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20; manifest section renamed 2026-12-30 by [0095](0095-link-section-rename.md), implementation pending)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

VA must decide whether to allow arbitrary `build.va` scripts during builds, or keep the build declarative via `va.toml` only.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — No `build.va`; declarative only** (proposed) | Arbitrary `build.va` script execution is disallowed during builds. Keep `va.toml` declarative: code generation and asset embedding use sandboxed comptime (Q-MET-3), and linking uses declarative manifest fields (spelled `[native]` when this was proposed; renamed to `[link]` on 2026-12-30, see the amendment below) or checked-in bindings. | Keeps builds deterministic; avoids breaking `va check` / `va lsp` (D-ECO-8); eliminates supply-chain code execution during dependency resolution; consistent with zero-hidden-allocator and zero-background-runtime design. | Some power users may miss the flexibility of custom build scripts. |
| **B — Allowed `build.va` scripts** | `build.va` scripts can run during builds with sandboxing. | Maximum flexibility for power users; arbitrary code execution during builds. | Breaks deterministic cross-compilation (D-CMP-5), slows down `va check` / `va lsp` (D-ECO-8), introduces supply-chain code execution risk during dependency resolution. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** No arbitrary `build.va` script execution during builds. Keep `va.toml` declarative: code generation and asset embedding use sandboxed comptime (Q-MET-3), and linking uses declarative manifest fields (the `[link]` section, per the 2026-12-30 amendment below) or checked-in bindings.

**Amendment 2026-12-30 (decision [0095](0095-link-section-rename.md)).** The manifest linking section is `[link]`, holding `assembly` (package assembly source VA assembles), `libs` (system libraries), and later `objects` (prebuilt object files). Dependency packages' `[link]` entries are honored, not only the root package's. `[native]` is the old name: it reads as external linked artifacts, while assembly files are package source. The rename is ruled but not yet implemented; the compiler still accepts only `[native]` today, and once the rename lands `[native]` becomes a plain error naming the fix, with no permanent alias. New code, docs, and design work must use `[link]`.

## Why

- Arbitrary build scripts break deterministic cross-compilation (D-CMP-5), slow down `va check` / `va lsp` (D-ECO-8), and introduce supply-chain code execution during dependency resolution
- Keeping `va.toml` declarative maintains consistency with other std components (no async/await, no background runtime)
- Users who need code generation can use comptime-evaluated functions in normal modules

## Consequences

- **Easier:** Deterministic builds; no supply-chain risk from build scripts; consistent `va check` / `va lsp` performance
- **Harder:** Some build automation patterns require module-level comptime code instead of scripts

## Open questions

- None. Q-MOD-4 is closed by this decision.

**Note:** All open sub-questions are now resolved.