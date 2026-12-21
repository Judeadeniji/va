# D-ECO-5 — Language versions

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20  
**Supersedes:** —  
**Superseded by:** —  

## Context

The language versioning scheme must balance flexibility during early development with long-term source compatibility for users.

## Options considered

1. **Proposed:** `0.x` before 1.0, with no compatibility promise except within a minor version; after 1.0, semantic versioning with editions; 1.0 is the first release that promises long-term source compatibility.
   - *Pros:* Clear progression; allows early experimentation; 1.0 provides a stable compatibility boundary; editions enable controlled breaking changes.
   - *Cons:* Requires careful definition of 1.0 boundary; may need clarification on what 1.0 means.

2. **Alternative:** 0.5 as the compatibility boundary.
   - *Pros:* Early stabilization.
   - *Cons:* Ambiguity about what 0.5 means; risks premature stabilization; unclear long-term compatibility.

3. **Alternative:** Semantic versioning from 0.1.
   - *Pros:* Simpler versioning model.
   - *Cons:* Breaking changes early could fragment the ecosystem; no clear compatibility boundary.

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) with amendment.** Language versions are `0.x` before 1.0, with full iteration freedom: breaking changes are permitted across 0.x minor bumps (0.1 → 0.2), with compatibility only guaranteed within a minor series (0.x.0 → 0.x.1). After 1.0, semantic versioning applies: breaking changes require a major version, and a major version may ship as an *edition* that coexists with the previous one.

**Amendments:**

- **Close the open sub-question:** 1.0 is the first release that promises long-term source compatibility. 0.5+ is an internal stabilization milestone toward 1.0, not a premature freeze.
- **Distinguish Compiler SemVer from Language Editions:** Compiler SemVer (1.x.y) is independent of Language Editions (e.g., 2027, 2030). New breaking changes ship as opt-in editions within the same 1.x compiler line, not as SemVer 2.0 drops of old editions. Packages on the latest edition must still compile dependencies pinned to older 1.0+ editions in the same build graph. Reserve a compiler SemVer 2.0.0 bump only if a legacy edition is formally retired.
- **Edition boundary definition:** An edition may alter surface syntax, new keywords, name-resolution defaults, and default lint/warning sets (D-DIA-6). Forbidden per-edition: ABI/calling conventions, core memory/type representations, no-NaN/no-undefined invariants, or cross-package type identity — so packages compiled under different editions interoperate seamlessly in the same binary (D-CMP-5).
- **Automated migration via nyx fix --edition:** Any breaking change in a new edition must ship with machine-applicable migration diagnostics (D-DIA-3) so upgrading a package’s declared edition is a mechanical `nyx fix --edition` step.
- **Std versioning and soundness-bugfix exceptions:** std ships with the toolchain and follows the same 1.x additive / edition-gated breaking policy, with explicit carve-outs for soundness and security bugfixes (e.g., closing type-system or memory-safety holes) which are exempt from compatibility guarantees and documented in the normative changelog (D-ECO-1).

**Why.** Editions (Rust's model) let a codebase opt into breaking changes on its own schedule, which is the only workable answer for a language with real users.

## Consequences

- **Easier:** Clear compatibility boundary at 1.0; early 0.x allows rapid iteration; editions enable controlled breaking changes without ecosystem fragmentation; automated migration via nyx fix --edition ensures smooth upgrades.
- **Harder:** Requires disciplined edition management; compiler must maintain multiple edition support; changelog must clearly document edition-specific changes.
- **Harder:** Ensuring soundness-bugfix exceptions are clearly documented and enforced.

## Open questions

- **Q-ECO-1:** Is there a formal RFC process, and where do proposals live — `docs/decisions/` or a separate repository?
- **Q-ECO-2:** What is the first release that promises source compatibility — 0.1, 0.5, or 1.0?
- **Q-ECO-3:** Is there a second implementation goal (a compiler in Nyx itself, or an interpreter), and does the spec need to be written for it?
- **Q-ECO-4:** How are security issues in the compiler and standard library handled?

## Open sub-questions (resolved)

- **Compatibility-start sub-question:** 1.0 is the first release that promises long-term source compatibility; 0.5+ is an internal stabilization milestone toward 1.0, not a premature freeze.
- **Edition interaction with multi-edition builds (D-MOD-6) and nyx fix (D-DIA-3):** Resolved by the amendments above.

**Note:** All open sub-questions are now resolved.