# D-ECO-4 — Reference implementation

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20  
**Supersedes:** —  
**Superseded by:** —  

## Context

The reference implementation defines the authoritative behavior of the language for specification compliance, testing, and documentation. It must be the single source of truth against which all other implementations are measured.

## Options considered

1. **Proposed:** OCaml compiler is the reference implementation; its source and versioned releases are authoritative, and any divergence between spec and compiler indicates a compiler bug.
   - *Pros:* Mature, widely used, stable, supports multiple targets, has an existing test ecosystem.
   - *Cons:* Requires maintaining OCaml tooling; may need careful version alignment with spec.

2. **Alternative:** Use a different language implementation (e.g., Rust or C++) as reference.
   - *Pros:* Potentially more modern tooling; could align with future language directions.
   - *Cons:* High cost to develop and maintain; risk of divergence; no existing ecosystem.

3. **Alternative:** No formal reference implementation; rely solely on prose specification.
   - *Pros:* Simpler structure.
   - *Cons:* Leads to ambiguity, inconsistent implementations, no reliable test suite, undermines spec integrity.

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) with amendment.** The OCaml compiler is the reference implementation. The reference implementation must:
- Be versioned and its source code must be included in the repository (e.g., in a `tools/ocaml/` directory or referenced via a specific commit hash in the spec).
- Provide a clear process for reporting discrepancies: when the spec and the compiler disagree, the spec is authoritative, and the compiler is considered to have a bug (subject to verification).
- Support multiple target architectures (native, WebAssembly, etc.) as part of its official support matrix.
- Include a test harness that validates that examples and conformance tests pass against the reference implementation.
- Be versioned alongside the language specification (e.g., tag releases with the same version numbers as the spec).

## Why

A single, authoritative reference implementation ensures that all tools, tests, and documentation are based on a consistent definition of the language, preventing ambiguity and facilitating verification.

## Consequences

- **Easier:** Clear authority for resolving spec vs. implementation disputes; stable test environment; easier to audit compliance.
- **Harder:** Requires maintaining the OCaml compiler in sync with spec updates; may require dedicated resources.
- **Harder:** Ensuring the reference implementation remains up-to-date with spec changes.

## Open questions

- **Q-ECO-1:** Is there a formal RFC process, and where do proposals live — `docs/decisions/` or a separate repository?
- **Q-ECO-2:** What is the first release that promises source compatibility — 0.1, 0.5, or 1.0?
- **Q-ECO-3:** Is there a second implementation goal (a compiler in Nyx itself, or an interpreter), and does the spec need to be written for it?
- **Q-ECO-4:** How are security issues in the compiler and standard library handled?

## Open sub-questions (resolved)

- **Reference implementation:** OCaml compiler is the authoritative reference; spec overrides implementation; versioned; includes source and test harness; supports multiple targets; provides clear bug reporting process.

**Note:** All open sub-questions are now resolved.