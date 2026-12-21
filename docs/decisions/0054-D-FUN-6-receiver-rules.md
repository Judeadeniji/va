# D-FUN-6 — Receiver Rules: Single-Step Auto-ref / Auto-deref

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

The `recv.method(args)` sugar must define receiver auto-ref / auto-deref behavior between `T` and `*T` without creating ambiguous multi-hop deref chains or implicit dynamic dispatch.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Single-step auto-ref / auto-deref** (proposed) | Auto-ref / auto-deref between `T` and `*T` only; no multi-hop deref chains; no implicit dynamic dispatch. | Eliminates `(&x).foo()` / `(*p).bar()` noise; keeps pointer indirection static and transparent; no ambiguous chains. | Some patterns require explicit conversion; not as permissive as languages with deep deref chains. |
| **B — Multi-hop deref chains** | Allow arbitrary deref chains (`***x` auto-derefed to reach a method). | Flexible for deeply nested pointer types; familiar from Rust/C++. | Ambiguous resolution; hidden pointer indirection; complicates static analysis; potential for surprising behavior. |
| **C — No auto-ref/deref** | Require explicit `(*p).method()` or `(&x).method()` everywhere. | Most explicit; no hidden behavior whatsoever. | Verbose; syntactic noise for common pointer method calls; contradicts ergonomic goals. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Keep deferred to D-FUN-6, anchored on single-step auto-ref / auto-deref between `T` and `*T` (no multi-hop deref chains and no implicit dynamic dispatch).

## Why

- Eliminates syntactic noise like `(&x).foo()` and `(*p).bar()`
- Keeps pointer indirection and dispatch static and transparent
- Prevents ambiguous multi-hop deref chains that complicate static analysis

## Consequences

- **Easier:** Cleaner syntax; static dispatch remains transparent; no ambiguous receiver types
- **Harder:** Some patterns require explicit type conversion or intermediate variables

## Open questions

- None. Q-FUN-6 is closed by this decision.

**Note:** All open sub-questions are now resolved.