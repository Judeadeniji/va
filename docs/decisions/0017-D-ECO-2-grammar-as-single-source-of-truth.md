# D-ECO-2 — Grammar as a single source of truth

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20  
**Supersedes:** —  
**Superseded by:** —  

## Context

The grammar must be the single source of truth to prevent divergence between documentation, parser, and tooling. A grammar duplicated in prose, in the parser, and in an editor plugin is three grammars that disagree. One file, three consumers.

## Options considered

1. **Proposed:** `grammar/nyx.ebnf` is the only grammar. Documentation generates syntax sections from it, parser tests are generated from it, tree-sitter grammar checked against it in CI.
   - *Pros:* Single source of truth; consistent behavior across consumers; enables automated consistency checks.
   - *Cons:* Requires tooling infrastructure to generate and verify.

2. **Alternative: Custom grammar DSL.** Invent a small DSL for the grammar instead of standard EBNF.
   - *Pros:* Potentially more expressive for precedence annotations.
   - *Cons:* Introduces new tooling; harder to read for non-toolchain experts; may not align with parser generators.

3. **Alternative: Duplicate grammar in prose and parser.** Keep separate prose grammar and parser implementation.
   - *Pros:* None significant.
   - *Cons:* Guarantees divergence; leads to inconsistent behavior between documentation and implementation.

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) with amendment.** `grammar/nyx.ebnf` is the only grammar. The documentation generates its syntax sections from it, the parser tests are generated from it, and the tree-sitter grammar is checked against it in CI.

**Amendment:** Close the open sub-question with **standard EBNF + explicit precedence/associativity table** rather than inventing a custom grammar DSL. Standard EBNF requires zero custom tooling to read, and an explicit precedence/associativity table (covering prefix, infix, and postfix binding powers, including `?` error propagation) maps 1-to-1 onto recursive descent + Pratt parser.

**Why.** A grammar duplicated in prose, in the parser, and in an editor plugin is three grammars that disagree. One file, three consumers.

## Consequences

- **Easier:** Single source of truth prevents divergence; standard EBNF readable by existing tooling; precedence table maps to parser structure cleanly.
- **Harder:** Requires tooling to generate docs and parser tests from grammar; CI must verify tree-sitter grammar against source.
- **Harder:** The precedence/associativity table must cover all binding contexts (expressions, declarations, patterns) and stay consistent with the parser.
- **Harder:** Standard EBNF cannot express associativity cleanly, so the separate table must be maintained alongside it without drift.

## Open questions

- **Q-ECO-1:** Is there a formal RFC process, and where do proposals live — `docs/decisions/` or a separate repository?
- **Q-ECO-2:** What is the first release that promises source compatibility — 0.1, 0.5, or 1.0?
- **Q-ECO-3:** Is there a second implementation goal (a compiler in Nyx itself, or an interpreter), and does the spec need to be written for it?
- **Q-ECO-4:** How are security issues in the compiler and standard library handled?
