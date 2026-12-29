# D-SAF-12 — Hard Soundness Guarantee for Safe Code

**Status:** Accepted (user-ratified 2026-12-21)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** decision 0081 (2026-12-29), for the unconditional zero-UB wording. The checked-operations half stands; manual allocator contract violations are named as able to corrupt memory, because heap ownership is not tracked.

## Context

VA must define what "safe code" guarantees. Undefined behavior in safe code would violate the language's safety contract.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Hard soundness guarantee** (selected, amended) | Zero UB in safe code; UB is strictly confined to explicit `unsafe` / FFI boundaries. Any safe-code UB bug is a mandatory soundness fix. Deterministic runtime traps remain valid in safe code. | Safe VA code can never exhibit UB; predictable security model; matches D-ECO-1 UB appendix and D-CMP-3 UB containment. | Compiler and std must be rigorous; any safe-code UB is a release-blocking bug. |
| **B — Practical/best-effort safety** | Safe code is "mostly safe" with rare UB edge cases tolerated. | Lower implementation burden. | Unpredictable; security-sensitive code cannot rely on safe-code guarantees. |

## Decision

**Accepted (user-ratified 2026-12-21).**

1. **Unconditional soundness in safe code:** Zero UB in safe code. All UB is confined strictly to explicit `unsafe` and FFI boundaries (per D-ECO-1), and any safe-code soundness hole is a mandatory fix (per D-ECO-5). Deterministic runtime traps remain valid in safe code. Closes Q-SAF-1.
2. **Bounds checks and `release-fast`:** Reconciled in favor of D-SAF-10 and D-CMP-3. D-SAF-1 is amended: `release-fast` retains all soundness-critical checks (including bounds checks) unless statically proven redundant by the compiler or explicitly bypassed via per-call `unsafe` operations (e.g., `@unchecked_index`).
3. **Data races (D-CON-6 reconciliation):** No v0 UB exception for safe code. Safe code cannot exhibit data races; any concurrency primitive that permits unsynchronized shared mutable state across threads must require `unsafe` in D-CON-6 until compile-time race-freedom enforcement is implemented.

## Why

- Provides a predictable security model for safe code.
- Aligns with D-ECO-1's UB appendix (UB confined to unsafe/FFI boundaries).
- Matches D-ECO-5's soundness-bugfix exception to compatibility guarantees.
- Consistent with D-CMP-3's explicit UB and invariant containment: LLVM lowering must not introduce UB (explicit checks/traps, no speculative UB flags, no `poison`/`undef`).

## Consequences

- **Easier:** Users can trust safe code; security analysis is simpler.
- **Harder:** Compiler and std development must be rigorous about soundness; any safe-code UB is release-blocking. `release-fast` cannot strip soundness checks globally; unchecked operations require explicit per-call `unsafe`. Concurrency primitives that allow unsynchronized shared mutable state must be gated behind `unsafe` until race-freedom is enforced at compile time.

## Open questions

- None. Q-SAF-1 is closed by this decision.

## Open sub-questions (resolved)

- **Q-SAF-1 — Safe-code guarantee:** Resolved — hard soundness guarantee; UB confined to `unsafe`/FFI boundaries; deterministic runtime traps remain valid.

**Note:** All open sub-questions are now resolved.
