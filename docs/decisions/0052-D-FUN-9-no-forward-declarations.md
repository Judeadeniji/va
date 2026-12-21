# D-FUN-9 — Order-Independent Top-Level Declarations

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

The language must decide whether functions require forward declarations (C-style prototypes) to support mutual recursion, or whether top-level declarations are order-independent.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Order-independent declarations** (proposed) | No forward prototypes; HIR collects all top-level signatures before typechecking bodies; bodyless declarations exist only for `extern` FFI functions. | No signature duplication; no drift between prototype and body; mutual recursion works out of the box; matches modern language practice (Go, Rust, TypeScript). | Slightly more complex front-end (HIR two-phase); requires signature collection before typechecking. |
| **B — Forward declarations required** | C-style prototypes needed for mutual recursion across modules; declarations must precede uses within a module. | Familiar from C/C++; simpler front-end implementation. | Signatures duplicated (prototype + body); drift risk; mutual recursion across modules awkward; violates explicit-once principle. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Order-independent top-level declarations (no C-style forward prototypes); bodyless declarations exist only for `extern` FFI functions.

## Why

- Forward prototypes duplicate signatures and invite drift
- HIR collects top-level signatures before typechecking bodies (D-CMP-8), making mutual recursion work out of the box
- Consistent with modern language practice and Nyx's explicit-design principles

## Consequences

- **Easier:** No signature duplication; no drift risk; mutual recursion works naturally
- **Harder:** Slightly more complex front-end; requires HIR signature collection phase

## Open questions

- None. Q-FUN-4 is closed by this decision.

**Note:** All open sub-questions are now resolved.