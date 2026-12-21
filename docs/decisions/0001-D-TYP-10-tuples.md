# D-TYP-10 — Tuples

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Anonymous products (tuples) need to share the array bracket syntax `[N]T` /
`[]T` without conflict. The parser/typechecker must disambiguate tuple vs. array
literals when no explicit target type is given, and the design must cover
1-tuples, out-of-bounds access, copyability, and liveness of destructured
values. This decision completes the tuple story that was accepted together with
D-FUN-1 (multiple return values).

The tuple syntax (`[i32, str]`, `[7, "a"]`, `[a, b] = pair`) was already
proposed on 2026-12-20 with D-FUN-1; this decision records the remaining
semantic rules.

## Options considered

1. **Keep bracket syntax untyped, disambiguate only by expected type.** Tuples
   and arrays share `[N]T` / `[]T` syntax; without a target type, the parser
   defaults to tuple. This is the simplest approach but leaves `[x]` ambiguous
   (1-tuple vs. array-of-size-1). Chosen for its minimal surface and because
   `void` already serves as the unit type for 0-tuples.

2. **Introduce dedicated tuple syntax `(A, B)`.** A separate parenthesis syntax
   for tuples completely avoids the array/tuple conflict. Rejected: it adds a
   new bracket/paren pair to remember, violates the language's "fewest
   footguns" principle, and conflicts with the existing array syntax that the
   language already uses for `[N]T` / `[]T`.

3. **Require explicit type annotation for all bracket literals.** Every `[...]`
   must carry a target type, eliminating ambiguity entirely. Rejected: it adds
   verbosity for the common case of short tuple literals and return values,
   contradicting the language's goal of lightweight syntax.

## Decision

Anonymous products share the array bracket syntax:
- Type syntax: `[i32, str]`, literal `[7, "a"]`, destructuring `[a, b] = pair`.
- Without an expected type, `[7, "a"]` defaults to a tuple literal; a
  single-element bracket `[x]` is treated as a 1-tuple (not `[]T`), since
  `[]T` requires a size annotation and `void` is a separate unit type.
- Access by index: `.0`, `.1`; `.k` with `k` out of bounds is a compile-time
  error.
- Destructuring in bare bindings, `var` bindings, and function parameters.
- Tuples are values, not references; they have no methods and cannot be extended.
- Copyability follows element copyability: all fields must be copyable for the
  tuple to be copyable; otherwise the binding is move-only.
- `[a, b] = pair` cannot outlive or alias invalidated backing storage; the
  destructured values are copied/moved as appropriate at the bind point.
- No 0-tuples exist; `void` is the separate unit type.

**Why.** Tuples carry multiple return values without forcing a named struct for
every two-value function. They are deliberately minimal so that named structs
remain the right choice for anything with meaning.

## Consequences

- **Easier:** Returning multiple values from functions is lightweight; tuple
  destructuring in `for` loops, `if` arms, and variable bindings is ergonomic.
- **Harder:** The expected-type disambiguation rule adds a compiler-writer
  consideration, but the rule is localized to the typechecker and is well-
  understood from prior art (e.g., Zig's type-disambiguated literals).
- **Foreclosed:** No dedicated `(A, B)` tuple syntax; callers who want a
  parenthesized syntax must use structs. The `[x]` 1-tuple convention is fixed.
- **Updates needed:** `02-types.md` D-TYP-10 section updated (completed);
  `README.md` settled table row updated (completed).

## Open questions

None. All tuple-specific questions are settled by this decision and by
D-FUN-1.

## References

- D-FUN-1 — Multiple return values (proposed 2026-12-20)
- D-TYP-4 — Structs are record declarations (accepted 2026-12-20)
- D-TYP-6 — Arrays, slices, many-pointers (accepted 2026-12-20)
- D-TYP-14 — Anonymous record types and literals (accepted 2026-12-20)
- 02-types.md — Types reference
- 14-tooling.md — Tooling reference