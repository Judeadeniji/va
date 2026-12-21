# D-MOD-11 — Target-Conditional Dependencies

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Nyx needs a way to express dependencies that are only resolved for certain target triples (e.g., OS-specific bindings).

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Target predicates in `nyx.toml`** (proposed) | Dependencies are expressed via target predicates (`[target.'cfg(os = "linux")'.dependencies]`) evaluated against the active target description (D-CMP-5). Lockfiles resolve and pin all target branches in a single unified lockfile. | Lets cross-platform libraries pull OS-specific bindings cleanly; prevents lockfile churn when developers build on different host OSes; single lockfile unifies all target variants. | Lockfile format complexity; requires target-triple awareness in the package manager. |
| **B — Separate lockfiles per target** | Each target gets its own lockfile; dependencies are resolved independently per target. | Simple per-target resolution; no cross-target lockfile interactions. | Duplicate dependencies across lockfiles; lockfile churn when switching targets; inconsistent dependency sets. |
| **C — No target-conditional dependencies** | All dependencies are available on all targets; platform-specific code uses `#[cfg]` guards in source. | Simplest approach; no lockfile complexity. | Bloats binaries with unused code on targets that don't need certain bindings; violates explicit-dependency principle. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Supported in `nyx.toml` via target predicates (`[target.'cfg(os = "linux")'.dependencies]`) evaluated against the active target description (D-CMP-5). Lockfiles resolve and pin all target branches in a single unified lockfile.

## Why

- Lets cross-platform libraries pull OS-specific bindings cleanly
- Prevents lockfile churn when developers build on different host OSes
- Single unified lockfile maintains consistent dependency sets across all targets

## Consequences

- **Easier:** Cross-platform libraries can opt into OS-specific bindings; single lockfile for all targets
- **Harder:** Lockfile format must express target conditions; package manager must evaluate cfg predicates

## Open questions

- None. Q-MOD-3 is closed by this decision.

**Note:** All open sub-questions are now resolved.