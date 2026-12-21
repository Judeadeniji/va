# D-MOD-12 — No Build Script Hook

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Nyx must decide whether to allow arbitrary `build.nyx` scripts during builds, or keep the build declarative via `nyx.toml` only.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — No `build.nyx`; declarative only** (proposed) | Arbitrary `build.nyx` script execution is disallowed during builds. Keep `nyx.toml` declarative: code generation and asset embedding use sandboxed comptime (Q-MET-3), and native linking uses declarative manifest fields (`[native]` / system library specs) or checked-in bindings. | Keeps builds deterministic; avoids breaking `nyx check` / `nyx lsp` (D-ECO-8); eliminates supply-chain code execution during dependency resolution; consistent with zero-hidden-allocator and zero-background-runtime design. | Some power users may miss the flexibility of custom build scripts. |
| **B — Allowed `build.nyx` scripts** | `build.nyx` scripts can run during builds with sandboxing. | Maximum flexibility for power users; arbitrary code execution during builds. | Breaks deterministic cross-compilation (D-CMP-5), slows down `nyx check` / `nyx lsp` (D-ECO-8), introduces supply-chain code execution risk during dependency resolution. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** No arbitrary `build.nyx` script execution during builds. Keep `nyx.toml` declarative: code generation and asset embedding use sandboxed comptime (Q-MET-3), and native linking uses declarative manifest fields (`[native]` / system library specs) or checked-in bindings.

## Why

- Arbitrary build scripts break deterministic cross-compilation (D-CMP-5), slow down `nyx check` / `nyx lsp` (D-ECO-8), and introduce supply-chain code execution during dependency resolution
- Keeping `nyx.toml` declarative maintains consistency with other std components (no async/await, no background runtime)
- Users who need code generation can use comptime-evaluated functions in normal modules

## Consequences

- **Easier:** Deterministic builds; no supply-chain risk from build scripts; consistent `nyx check` / `nyx lsp` performance
- **Harder:** Some build automation patterns require module-level comptime code instead of scripts

## Open questions

- None. Q-MOD-4 is closed by this decision.

**Note:** All open sub-questions are now resolved.