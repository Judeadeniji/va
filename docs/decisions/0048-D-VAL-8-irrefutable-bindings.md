# D-VAL-8 — Irrefutable-Only Patterns in Bare Bindings

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

The language must decide whether bare `var` bindings and `let` bindings can use refutable patterns (which may fail at runtime) or only irrefutable patterns (which always match).

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Irrefutable patterns only** (proposed) | Allow identifiers, `_`, tuple destructuring `[a, b]`, and single-variant struct destructuring in bare/var bindings; restrict refutable patterns to `switch`, `if`, `while`. | Guarantees total static safety; no hidden runtime traps on mismatch; no awkward `else` tail syntax needed; aligns with D-TYP-10. | Slightly more verbose for destructuring error-prone cases; must use `switch`/`if` for refutable patterns. |
| **B — Allow refutable patterns** | Allow any pattern in bare bindings, with implicit traps or `else` tail on mismatch. | Concise for common destructuring patterns; familiar from other languages. | Hidden runtime traps or awkward else syntax; less predictable; conflicts with static safety guarantees. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Allow only irrefutable patterns in bare and `var` bindings (identifiers, `_`, tuple destructuring `[a, b]`, and single-variant struct destructuring). Restrict refutable patterns to `switch`, `if`, and `while`.

## Why

- Refutable patterns in bare bindings require either hidden runtime traps on mismatch or awkward else tail syntax
- Irrefutable-only bindings guarantee total static safety at binding sites
- Aligns with D-TYP-10's principle of explicit, predictable semantics

## Consequences

- **Easier:** Static safety guaranteed; no hidden runtime behavior at bindings
- **Harder:** Refutable destructuring requires explicit `switch`/`if`/`while` rather than bare bindings

## Open questions

- None. Q-VAL-2 is closed by this decision.

**Note:** All open sub-questions are now resolved.