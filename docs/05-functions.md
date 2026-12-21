# 5 — Functions

**Status:** Working draft. Nothing here is ratified.

## Function declarations

### D-FUN-1 — Tuple returns

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Functions support tuple returns via `-> (T1, T2, ...)` or `-> (T1 | T2)`. Multiple return values are unpacked at call sites with destructuring assignment.

### D-FUN-2 — Value capture only

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Closures capture values by copy; `fn[name]` allocator syntax required when capturing; no `&` capture; no implicit allocation.

### D-FUN-3 — Recursion and TCO

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Recursion is supported. Tail-call optimization (TCO) is not guaranteed; opt-in lint deferred.

### D-FUN-4 — Methods

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Methods use `p.len()` sugar; `self` naming and receiver rules in Q-FUN-6 / D-FUN-6.

### D-FUN-5 — Rest parameters

**Proposed.** TypeScript-style rest-parameter syntax (`...args`).

### D-FUN-6 — receiver auto-ref/deref

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Single-step auto-ref / auto-deref between `T` and `*T`; no multi-hop deref chains; no implicit dynamic dispatch.

## Open questions

- **Q-FUN-1** (Deferred) Generic functions — out of scope in v0 per D-TYP-21. Reopens with Q-TYP-1.
  Amended 2026-12-21: see D-TYP-22 (schedule and direction).
- **Q-FUN-2** (Closed 2026-12-20 by D-FUN-7) Is there an `inline` keyword, and does it mean anything beyond a hint? (Proposal: `inline` is a hint, and the optimizer is free to ignore it.)
- **Q-FUN-3** (Closed 2026-12-20 by D-FUN-8) Are there function attributes for calling convention, e.g. `#[naked]`, `#[interrupt]`, `#[cold]`? Which ones are in v0?
- **Q-FUN-4** (Closed 2026-12-20 by D-FUN-9) Can a function be declared before its body is defined, for mutual recursion across modules? (Proposal: no forward declarations; module-level order independence covers it.)
- **Q-FUN-5** (Closed 2026-12-20 by D-FUN-10) Is `self` by value ever allowed, and what does it mean for a struct that is not `Copy`?
- **Q-FUN-6** Receiver rules for the `recv.method(args)` sugar (D-FUN-6):
  - When the first parameter is `*T` and the receiver already has type `*T`, no multi-hop deref chains and no implicit dynamic dispatch.

## Cross-references

- Closures and captures: [03 Values & Bindings](03-values-and-bindings.md).
- Allocator `fn[name]` syntax: [07 Memory](07-memory.md).
- Receiver types: D-FUN-6.