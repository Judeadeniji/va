# D-ECO-1 — Shape of the spec

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20  
**Supersedes:** —  
**Superseded by:** —  

## Context

The specification is the contract between implementations. It must be precise, stable, and allow multiple implementations to exist without conflicting.

## Options considered

1. **Proposed: Separate normative (spec/) from informative (outside spec/); use MUST/SHOULD/MAY for rules; include conformance tests in spec/tests/; maintain a normative changelog per version.**
   - *Pros:* Clear separation of concerns; enables multiple implementations; tests ensure compliance.
   - *Cons:* Requires discipline in documentation structure; requires test infrastructure.

2. **Alternative: Merge normative and informative material; no test suite; no changelog.**
   - *Pros:* Simpler structure.
   - *Cons:* No formal contract; implementations may disagree on edge cases; hard to audit changes.

3. **Alternative: Use a custom grammar DSL instead of EBNF.**
   - *Pros:* Potentially more expressive.
   - *Cons:* Introduces new tooling; harder to read for non-toolchain experts; may not align with parser generators.

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) with amendments.** A normative specification in `spec/`, organized by area, with:

- Normative text for every rule, using MUST/SHOULD/MAY deliberately.
- A conformance test suite in `spec/tests/`, where each test names the rule it exercises.
- An appendix listing undefined behavior (see [16 Safety](../16-safety.md)).
- A changelog per version, listing every normative change.

**Amendments:**

- **Close the open sub-question with EBNF + explicit precedence/associativity table:** Lock the proposal (standard EBNF + separate operator table) rather than inventing a custom grammar DSL. Standard EBNF requires zero custom tooling to read, and an explicit precedence/associativity table (covering prefix, infix, and postfix binding powers, including ? error propagation) maps 1-to-1 onto recursive descent + Pratt parser.

- **Assign stable rule IDs to normative clauses ([area.topic.rule]) and enforce test metadata in CI:** For spec/tests/ to reliably name the rule each test exercises, every normative rule in spec/ needs a stable, greppable identifier. Require conformance tests to declare structured headers (#[rule], expected outcome: pass, specific diagnostic code from D-DIA-2, or runtime trap) so CI can verify rule-to-test traceability automatically.

- **Broaden and sharpen the UB Appendix (16 Safety alignment):** In a low-footgun language with no undefined values, calling an appendix simply "undefined behavior" risks conflating C-style UB with deterministic traps. Structure the appendix into three explicit categories:
  * Undefined Behavior: Strictly confined to explicit unsafe/FFI boundaries (e.g., invalid raw *T dereference or violated extern ABI contracts)—never reachable in safe code.
  * Checked Runtime Traps: Deterministic aborts (such as bounds checks or failing @int_cast(x)) that are guaranteed to trap rather than exhibit UB.
  * Implementation-Defined Behavior: Target-dependent details governed by the target description (D-CMP-5), such as usize width or default record field layout.

- **Tag normative changelog entries by Language Edition (D-MOD-6 alignment):** Require each normative changelog item to state whether it applies universally or is gated behind a specific language edition so alternative implementations can support multi-edition dependency graphs cleanly.

**Why.** Separating normative from informative is what lets a second implementation exist without arguing about intent. A formal spec with tests and changelog gives a second implementation an unambiguous contract without freezing tutorials or ADRs.

## Consequences

- **Easier:** Second implementations can exist with confidence; test suite catches specification drift; changelog enables auditable version history; rule IDs enable precise test targeting.
- **Harder:** Documentation must be structured precisely; test suite must be maintained; changelog must be consistently formatted; precedence table must be exhaustive.
- **Harder:** The UB Appendix must be carefully written to avoid conflating different classes of unsafe behavior.
- **Harder:** Rule IDs must be chosen carefully to avoid conflicts and remain stable across versions.
- **Harder:** The precedence table must align with the parser and AST construction.

## Open questions

- **Q-ECO-1:** Is there a formal RFC process, and where do proposals live — `docs/decisions/` or a separate repository?
- **Q-ECO-2:** What is the first release that promises source compatibility — 0.1, 0.5, or 1.0?
- **Q-ECO-3:** Is there a second implementation goal (a compiler in Nyx itself, or an interpreter), and does the spec need to be written for it?
- **Q-ECO-4:** How are security issues in the compiler and standard library handled?

