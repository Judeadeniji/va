# D-MOD-9 — Package Registry & Operator

**Status:** Accepted (user-ratified 2026-12-21, amended)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Nyx needs a mechanism for discovering and loading packages. In `v0.1`, packages are located via Git URLs; for `1.0`, a central index is needed while maintaining backward compatibility.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Git URLs + content-addressed tarballs + central index for 1.0** (selected, amended) | `v0.1` resolves dependencies by Git URL (pinned to immutable commits/tags) or direct HTTPS tarball URL, verified against SHA-256 lockfile hashes. At `1.0`, an official Nyx-operated central metadata index (`pkg.nyx-lang.org`) is added, backed by SHA-256 lockfile hashes (D-MOD-6) and local `vendor/` mirrors (D-MOD-5). | Avoids operating central registry infrastructure and namespace squatting before 1.0 stabilizes; hash-pinned lockfiles make migrating from Git URLs to a central index seamless; preserves deterministic offline builds. | Central index operation requires ongoing maintenance, security, and moderation responsibility; migration path needed for existing v0.1 users. |
| **B — Central registry only from v0.1** | Central index from the start; no Git URL support. | Simple from the start; single source of truth. | Premature infrastructure/moderation overhead; namespace squatting risk; breaks v0.1 compatibility. |
| **C — No registry, Git only forever** | Dependencies are always Git URLs; no central index ever. | Zero infrastructure overhead; full decentralization. | Harms discoverability, dependency-graph resolution ergonomics, and ecosystem growth at 1.0+; no publisher-friendly workflow. |

## Decision

**Accepted (user-ratified 2026-12-21, amended).** For `v0.1`, Nyx resolves dependencies exclusively via **Git URLs and SHA-256 content-addressed tarballs** with no central registry. At `1.0`, Nyx introduces an official central package index (`pkg.nyx-lang.org`) operated by the **official Nyx project** (under D-ECO-9 governance), backed by SHA-256 lockfile hashes (D-MOD-6) and local `vendor/` mirrors (D-MOD-5). Closes Q-MOD-1.

### Rules

- **`v0.1` decentralized dependency sources:** During `0.x`, manifests reference dependencies by Git URL (pinned to immutable commits/tags) or direct HTTPS tarball URLs, verified against SHA-256 lockfile hashes (D-MOD-6). No central registry infrastructure is operated in `0.x`.
- **`1.0` official central index and operator (closes Q-MOD-1):**
  - At `1.0`, the official Nyx project launches and operates `pkg.nyx-lang.org` under the governance authority defined in D-ECO-9 (Project Lead, or the `1.0+` maintainer council if established).
  - Private/third-party registries, direct Git/tarball URLs, and local `vendor/` mirrors (D-MOD-5) remain first-class supported mechanisms alongside the central index.
- **Thin metadata index over content-addressed artifacts:** `pkg.nyx-lang.org` acts as a lightweight version and dependency metadata index pointing to immutable, SHA-256-verified release tarballs — keeping lockfile hashes (D-MOD-6) as the sole integrity source of truth.
- **Immutability and version yanking (D-MOD-6):** Published versions are strictly immutable and cannot be overwritten or hard-deleted. Broken, retracted, or vulnerable releases are handled solely via version yanking (D-MOD-6).
- **Namespace ownership and anti-squatting policy:** Packages use verified ownership (scoped `owner/pkg` or domain-verified namespaces), accompanied by an official operator policy allowing reclamation of parked or squatted names that ship no substantive releases.
- **Deferred `1.0` operational sub-questions:** Publishing authentication mechanics (OIDC / API tokens), index signing key management and rotation, and CDN/mirror hosting topology are explicitly deferred as open sub-questions to be settled prior to the `1.0` registry rollout.

## Why

- Avoids operating central registry infrastructure and namespace squatting before 1.0 stabilizes.
- Hash-pinned lockfiles make migrating from Git URLs to a central index seamless.
- Local vendor mirrors provide offline fallback and reduce network dependence.
- Explicitly settles registry ownership (Q-MOD-1).

## Consequences

- **Easier:** Predictable dependency resolution; seamless migration from v0.1 Git dependencies; deterministic offline/air-gapped builds via `vendor/` mirrors.
- **Harder:** Central index requires ongoing operational, security, and namespace-moderation responsibility; migration path from v0.1 must be documented.
- **Cost:** `v0.1` users lack centralized package search/discovery and must specify explicit Git or tarball URLs.

## Open questions

- **Q-MOD-1** (Closed 2026-12-20 by D-MOD-9; final 2026-12-21) Is there a registry, and who runs it? Git URLs + content-addressed tarballs in v0.1; an official Nyx-operated central metadata index (`pkg.nyx-lang.org`) at 1.0, backed by SHA-256 lockfile hashes (D-MOD-6) and local `vendor/` mirrors (D-MOD-5).
- **Deferred `1.0` operational sub-questions:**
  - Publishing authentication mechanics (OIDC / API tokens).
  - Index signing key management and rotation.
  - CDN/mirror hosting topology.

**Note:** Q-MOD-1 is resolved; the deferred operational sub-questions are to be settled prior to the `1.0` registry rollout.
