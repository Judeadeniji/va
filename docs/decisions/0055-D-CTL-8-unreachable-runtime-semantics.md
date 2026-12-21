# D-CTL-8 — Runtime semantics of `unreachable`

**Status:** Accepted (user-ratified 2026-12-21, amended — reconciled with D-ERR-13)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —
**Note:** Reconciled with D-ERR-13: the checked-trap rule for `unreachable` stands, and reaching it is an ordinary panic that unwinds to the task boundary.

## Context

D-CTL-4 defines `unreachable` as a diverging statement of type `never`, and D-CTL-6 establishes the `defer` rules. D-SAF-3 establishes that reaching `unreachable` at runtime is not undefined behavior. D-ERR-13 establishes that panics unwind to the enclosing task boundary, run `defer` in LIFO order, and are observed at `join()`. To make lowering deterministic across `debug`, `release-safe`, and `release-fast` builds, the exact runtime termination and cleanup semantics must be specified and kept consistent with D-ERR-13.

## Decision

**Accepted (user-ratified 2026-12-21, amended).** Reaching `unreachable` at runtime is a **checked trap** that raises an **ordinary panic** across all build modes (`debug`, `release-safe`, and `release-fast`). The compiler must never lower `unreachable` to LLVM `unreachable` undefined behavior, and may elide the trap only when static analysis proves the path unreachable. Reaching `unreachable` diverges immediately — it never acts as a loop `break` or `continue` and never produces a value.

### Rules

- **No UB in any build mode (D-SAF-12 / D-CMP-3):**
  - `unreachable` remains a deterministic checked trap in `debug`, `release-safe`, and `release-fast`.
  - During MIR-to-LLVM lowering (D-CMP-3), `unreachable` lowers to a `cold noreturn` call to the Nyx panic runtime — never to LLVM's `unreachable` instruction (which allows backwards UB propagation and check elimination).
  - The optimizer may elide the trap *only* when static control-flow or value-range analysis proves the path dead.
- **Ordinary panic and unwinding (D-ERR-13 / D-ERR-10 / D-SAF-3):**
  - Reaching `unreachable` triggers an ordinary Nyx panic, unwinding to the enclosing task boundary and executing active `defer` blocks in LIFO order.
  - Panics are non-recoverable (no `recover()`). Across task boundaries, a panicked task is observed at `join()` as a `T | E` error value carrying the panic tag (D-ERR-10, D-ERR-13).
  - If a panic reaches the top of `main` or an unjoined task boundary, the runtime prints a diagnostic and backtrace and terminates the process with exit code `101`.
- **Divergence and control-flow scope:**
  - `unreachable` has diverging (`noreturn` / bottom) type and terminates execution along the current path immediately.
  - It is never a structured loop transfer (`break` or `continue`) and never yields a normal expression value.

## Alternatives considered

| Alternative | Reason rejected |
| --- | --- |
| **Option B — Lower `unreachable` to LLVM `unreachable` UB in `release-fast`** | Rejected. Violates D-SAF-12's hard soundness guarantee and D-CMP-3's UB containment by introducing UB into safe code. |
| **Option C — Immediate process abort without unwinding or `defer` execution** | Superseded by D-ERR-13. Breaks resource cleanup guarantees and unified task-panic observation at `join()`. |

## Why

- Preserves zero-UB soundness in safe code across all optimization levels (D-SAF-12).
- Avoids LLVM UB back-propagation hazards (D-CMP-3).
- Keeps runtime failure semantics uniform with D-ERR-13 panics.

## Consequences

- **Soundness preserved in `release-fast`:** Exhaustiveness guards and post-check `unreachable` markers cannot silently fall through into UB under optimization.
- **Cost:** Retains a branch-to-panic call on dynamic paths where static analysis cannot prove unreachability, even in `release-fast`.
- **Uniform cleanup:** `defer` runs in LIFO order during unwinding to the task boundary, consistent with D-ERR-13 and D-CTL-6.
