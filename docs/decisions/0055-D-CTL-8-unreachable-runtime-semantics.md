# D-CTL-8 — Runtime semantics of `unreachable`

**Status:** Proposed  
**Date:** 2026-12-20  
**Supersedes:** —  
**Superseded by:** —  

## Context

D-CTL-4 defines `unreachable` as a diverging statement of type `never`, and D-CTL-6 establishes `defer` cleanup behavior during panic unwinding. D-SAF-3 establishes that reaching `unreachable` at runtime is not undefined behavior. To make lowering deterministic across `debug`, `release-safe`, and `release-fast` builds—and consistent with `defer` (`D-CTL-6`) and structured concurrency (`D-CON-8`, `D-CON-9`)—the exact runtime termination and cleanup semantics must be specified.

## Decision

1. **Panic terminates the process:** Executing `unreachable` at runtime terminates the process immediately with a non-zero exit status. It invokes the configured panic hook (`Q-RUN-4`) and captures a stack trace where supported, but does NOT unwind the stack or run any `defer` blocks.
2. **No unwind, no defer:** `defer` blocks do NOT run on panic. Once `unreachable` executes, no cleanup runs. This aligns with Pillar 1 (Predictable cost — no landing-pad tables, no unwinding machinery, no invisible cost at the call site) and Pillar 2 (No hidden control flow — panic is not recoverable control flow, and `defer` running on panic would be invisible exit-path behavior).
3. **All build modes protected (`Q-SAF-4`):** `unreachable` is a checked trap in **all build modes** (`debug`, `release-safe`, and `release-fast`). The compiler MUST NOT lower `unreachable` to LLVM `unreachable` UB in any optimization mode. The optimizer may elide the trap only when control-flow or value-range analysis proves the path is statically dead.
4. **Divergence scope:** Reaching `unreachable` diverges immediately—it never acts as a loop `break`/`continue` and never returns a value from the enclosing function.

## Alternatives considered

| Alternative | Reason rejected |
| --- | --- |
| **panic=unwind** — run `defer` blocks in LIFO order during panic unwinding | Rejected. Violates Pillar 1 (Predictable cost): unwinding requires landing-pad tables, stack walking, and cleanup machinery that is invisible at the call site. Violates Pillar 2 (No hidden control flow): `defer` running on panic is hidden control flow, not visible as a normal exit path. Deferred to post-v0 or embedded targets where unwinding tables are undesirable. |

## Thread failure without unwinding

Without unwinding, a panicking thread terminates the process immediately; there is no parent thread to observe the failure and no stack to walk. If thread failure must be surfaced without terminating the process, the code should use explicit `T | E` result types and postfix `?` propagation rather than `unreachable`/`panic`. This keeps thread failure within Nyx's "errors as values" model (D-ERR-1) rather than turning it into an out-of-band panic signal.

## Consequences

- **Soundness preserved in `release-fast`:** Exhaustiveness guards and post-check `unreachable` markers cannot silently fall through into UB under optimization.
- **No hidden cleanup cost:** `defer` only runs on normal exit paths, matching Pillar 1 and Pillar 2.
- **Conflict with D-CON-9:** D-CON-9 currently specifies that joining a panicking thread returns `T | E` instead of re-panicking. That mechanism requires panic propagation between threads, which is incompatible with "panic terminates the process." D-CON-9 should be revised (panic terminates the process immediately; `join` cannot observe a panicking thread) or D-CTL-8 should be scoped so that "panic terminates the process" applies only when the panic reaches the main thread or an unjoined thread.
