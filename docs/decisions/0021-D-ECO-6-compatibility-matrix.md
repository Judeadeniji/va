# D-ECO-6 — Compatibility matrix

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20; amended 2026-12-30)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** [0094](0094-versioned-internal-abi.md), in part: the treatment of pure-VA calling conventions below was replaced on 2026-12-30. The rest of this record stands.

## Context
The compatibility matrix captures what is stable across compiler versions and releases, guiding users, tooling, and CI pipelines.

## Options considered
1. **Proposed:** A compatibility matrix with rows for diagnostic codes, CLI flags, compiler internals, ABI, std API, manifest/lockfile, JSON schema, CLI exit codes, and human diagnostic prose; explicit ABI vs. API boundaries; std versioning aligned with D-ECO-5; rows for JSON schema, CLI exit codes, human diagnostic prose; all rows stable after 1.0.
   - *Pros:* Clear guidance for tooling and users; prevents accidental breaking changes; aligns with existing versioning policies.
   - *Cons:* Requires careful definition of what is stable; ongoing maintenance.

2. **Alternative:** No matrix; rely on informal conventions.
   - *Pros:* Simpler.
   - *Cons:* Leads to ambiguity, inconsistent tooling, higher risk of breaking changes.

3. **Alternative:** Full SemVer for everything.
   - *Pros:* Simpler versioning model.
   - *Cons:* Overly restrictive; would require full ABI stability which is impractical.

## Decision
**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) with amendment.** A compatibility matrix with rows for diagnostic codes, CLI flags, compiler internals, ABI, std API, manifest/lockfile, JSON schema, CLI exit codes, and human diagnostic prose; explicit ABI vs. API boundaries; std versioning aligned with D-ECO-5; rows for JSON schema, CLI exit codes, and human diagnostic prose; all rows stable after 1.0.

**Amendments:**
- **Close the open sub-question (ABI vs. API boundary), as amended 2026-12-30 by [0094](0094-versioned-internal-abi.md):** C / OS FFI boundaries have a stable ABI: calling conventions and data layouts for extern "c" functions and C-layout types (`#[c]`) are stable per target platform description (D-CMP-5). The VA internal calling convention is a documented, versioned ABI: stable within an internal ABI version, changeable before 1.0 only with an explicit ABI version bump recorded in a decision, and frozen at 1.0 under this matrix. The 2026-12-30 ruling covered the calling convention only. Std ABI and default struct/union layouts (such as niche packing for `T | null`) remain not stable across compiler releases, because std and all dependencies are compiled from source per target (D-CMP-5) and prebuilt binary VA libraries are not distributed across compiler versions.
- **Align std versioning with D-ECO-5:** Change "Standard library API: Semver, independently versioned after 1.0" to reflect that std ships with the toolchain and follows the 1.x additive / edition-gated compatibility policy (D-ECO-5) rather than being versioned independently of compiler intrinsics and language editions.
- **Add rows for --message-format=json schema, CLI exit codes, and human diagnostic text:**
  - JSON diagnostic schema (D-DIA-4): Versioned via "schema": N; additive fields within a schema version, breaking layout changes increment the schema version.
  - CLI exit codes (D-DIA-7): Stable after 1.0 (0 success, 1 compile error, 2 CLI usage error or ICE).
  - Human diagnostic prose (D-DIA-1): Explicitly not stable—improving error wording or help text is always permitted; tools and tests must rely on diagnostic codes and --message-format=json.

## Why
A compatibility matrix provides a clear, stable reference for tooling, CI, and users, preventing accidental breaking changes and aligning with the language's versioning and edition model.

## Consequences
- **Easier:** Tooling and CI can rely on stable diagnostic codes and exit codes; users know which parts of the compiler are stable; versioning is clear.
- **Harder:** Requires careful maintenance of the matrix as the compiler evolves; must ensure rows stay accurate as features evolve.
- **Harder:** Must ensure that the matrix does not inadvertently restrict legitimate compiler improvements that are ABI-stable.

## Open questions
- **Q-ECO-1:** Is there a formal RFC process, and where do proposals live — `docs/decisions/` or a separate repository?
- **Q-ECO-2:** What is the first release that promises source compatibility — 0.1, 0.5, or 1.0?
- **Q-ECO-3:** Is there a second implementation goal (a compiler in VA itself, or an interpreter), and does the spec need to be written for it?
- **Q-ECO-4:** How are security issues in the compiler and standard library handled?

## Open sub-questions (resolved)
- **ABI vs. API boundary:** Resolved, amended 2026-12-30 (C/OS FFI ABI stable per platform; VA internal calling convention documented and versioned per 0094; std ABI and default layouts not stable across releases).
- **JSON schema row:** Added with versioning and additive field policy.
- **CLI exit codes row:** Added with stable exit codes after 1.0.
- **Human diagnostic prose row:** Added with explicit non-stability note.

**Note:** All open sub-questions are now resolved.