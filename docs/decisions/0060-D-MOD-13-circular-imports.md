# D-MOD-13 — Circular Imports

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Nyx must decide how to handle circular import dependencies between packages, and between modules within a single package.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Package cycles hard error; intra-package mutual recursion allowed** (proposed) | Package cycles (A imports B, B imports A) are a hard error (strict package DAG per D-MOD-1). Within a single package, mutually recursive types and functions across modules are allowed (D-FUN-9), while circular comptime constant dependencies fail with a cycle trace (D-DIA-1). | Preserves parallel package-level compilation; lets multi-file modules split mutually dependent types cleanly without artificial "god files"; clear error messages for cross-package cycles. | Some restructuring needed when converting from allowlisted to error patterns; comptime cycle traces add diagnostic complexity. |
| **B — Allow package cycles** | Package cycles are permitted; the linker or resolver handles them. | No restructuring needed for existing code. | Breaks parallel package-level compilation; can cause unpredictable resolution order; makes build graphs cyclic and potentially infinite. |
| **C — Lazily resolved imports** | Circular imports are resolved lazily at runtime. | Allows circular dependencies by deferring resolution. | Introduces runtime overhead; breaks static analysis; inconsistent with Nyx's compile-time-first philosophy. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Package cycles are a hard error (strict package DAG per D-MOD-1). Within a single package, mutually recursive types and functions across modules are allowed (D-FUN-9), while circular comptime constant dependencies fail with a cycle trace (D-DIA-1).

## Why

- Preserves parallel package-level compilation (vital for `nyx check` performance)
- Lets multi-file modules split mutually dependent types cleanly without artificial "god files"
- Compile-time cycle traces provide clear diagnostics rather than silent runtime failures

## Consequences

- **Easier:** Clear compile-time errors for cross-package cycles; modular structure encouraged
- **Harder:** Some existing code with package cycles must be restructured (split into a single package or re-architectured)

## Open questions

- None. Q-MOD-5 is closed by this decision.

**Note:** All open sub-questions are now resolved.