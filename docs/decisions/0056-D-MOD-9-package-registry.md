# D-MOD-9 — Package Registry & Operator

**Status:** Accepted (2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Nyx needs a mechanism for discovering and loading packages. In v0.1, packages are located via Git URLs; for 1.0, a central index is needed while maintaining backward compatibility.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Git URLs + content-addressed tarballs + central index for 1.0** (proposed) | v0.1 uses Git URLs with `nyx.toml` dependencies. A central index (`pkg.nyx-lang.org`) is added for 1.0, backed by SHA-256 lockfile hashes (D-MOD-6) and local `vendor/` mirrors (D-ECO-3). | Avoids operating central registry infrastructure and namespace squatting before 1.0 stabilizes; hash-pinned lockfiles make migrating from Git URLs to a central index seamless. | Central index operation requires ongoing maintenance; migration path needed for existing v0.1 users. |
| **B — Central registry only from v0.1** | Central index from the start; no Git URL support. | Simple from the start; single source of truth. | Premature central infrastructure; namespace squatting risk; breaks v0.1 compatibility. |
| **C — No registry, Git only forever** | Dependencies are always Git URLs; no central index ever. | Zero infrastructure overhead; full decentralization. | No path to 1.0 publisher-friendly workflow; discoverability limits adoption. |

## Decision

**Accepted (2026-12-20).** Git URLs + content-addressed tarballs in v0.1, adding an official central index (`pkg.nyx-lang.org`) for 1.0, backed by SHA-256 lockfile hashes (D-MOD-6) and local vendor mirrors (D-ECO-3).

## Why

- Avoids operating central registry infrastructure and namespace squatting before 1.0 stabilizes
- Hash-pinned lockfiles make migrating from Git URLs to a central index seamless
- Local vendor mirrors provide offline fallback and reduce network dependence

## Consequences

- **Easier:** Predictable dependency resolution; seamless migration from v0.1 Git dependencies
- **Harder:** Central index requires ongoing maintenance; migration path from v0.1 must be documented

## Open questions

- None. Q-MOD-1 is closed by this decision.

**Note:** All open sub-questions are now resolved.