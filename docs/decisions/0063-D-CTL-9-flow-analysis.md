# D-CTL-9 — Flow analysis

**Status:** Accepted (user-ratified 2026-12-21), direction only
**Date:** 2026-12-21
**Supersedes:** —
**Superseded by:** —

## Context

D-CON-2's must-consume rule for `JoinHandle(T)` requires the compiler to know,
on every exit path, whether a non-copyable value has been consumed. D-CTL-7's
unreachable-code detection and definite-initialization checks need the same
control-flow information. These are core language guarantees, not optional
lints, so the front end must perform flow analysis over HIR/MIR.

## Decision

**Accepted (user-ratified 2026-12-21), direction only.**

The compiler performs control-flow analysis over HIR/MIR. It is a core
capability, not an optional lint pass.

### v0.1 includes

- **Must-consume checking for non-copyable values.** `JoinHandle(T)` (D-CON-2)
  is the first. Every exit path must consume the value: `return`, `break`,
  `continue`, `?`.
- **Unreachable-code detection** (D-CTL-7), no longer limited to what is
  provable without flow analysis.
- **Definite-initialization and use-before-assignment checks.** Accepted
  (user-ratified 2026-12-21): in v0.1.

### Non-copyable types

Compiler-defined only in v0.1. Users cannot define their own. Accepted
(user-ratified 2026-12-21). `JoinHandle(T)` and `CancelSource` (D-CON-15)
are the non-copyable, must-consume types in v0.1 (D-MEM-9 amendment).

### Not included

No borrow checker, no lifetime inference, no aliasing proofs, no lifetime
annotations (D-VIS-3).

## Why

Must-consume checking needs it. It improves diagnostics (Pillar 4) and makes
safety checks cheaper to prove away (Pillar 1).

## Costs

A larger front end in v0.1. Every new analysis needs a pillar check.

## Open sub-questions

- **Open sub-question (Proposed):** How are failures worded so the error names
  the exit path that drops the value? (Pillar 4.)

## References

- D-CTL-7 — Unreachable code
- D-CON-2 — Spawning
- D-MEM-9 — No Move Keyword / Affine Move Semantics
- D-VIS-2 — Pillars
- D-VIS-3 — Non-goals for 1.0
- [00 Vision](../00-vision.md)
- [04 Control Flow](../04-control-flow.md)
