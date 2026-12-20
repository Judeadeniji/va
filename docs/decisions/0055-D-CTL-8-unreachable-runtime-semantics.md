# D-CTL-8 — Runtime semantics of `unreachable`

**Status:** Accepted (2026-12-20)  
**Date:** 2026-12-20  
**Supersedes:** —  
**Superseded by:** —  

## Context

D-CTL-4 defines `unreachable` as a diverging statement of type `never`, and D-CTL-6 establishes `defer` cleanup behavior during panic unwinding. D-SAF-3 establishes that reaching `unreachable` at runtime is not undefined behavior. To make lowering deterministic across `debug`, `release-safe`, and `release-fast` builds—and consistent with `defer` (`D-CTL-6`) and structured concurrency (`D-CON-8`, `D-CON-9`)—the exact runtime termination and cleanup semantics must be specified.

## Decision

1. **Panic equivalence:** Executing `unreachable` at runtime triggers a deterministic panic with the message `"reached unreachable code"`, invoking the configured panic hook (`Q-RUN-4`) and capturing a stack trace where supported.
2. **All build modes protected (`Q-SAF-4`):** The compiler MUST NOT lower `unreachable` to LLVM `unreachable` UB in any optimization mode (`debug`, `release-safe`, or `release-fast`). The optimizer may elide the trap only when control-flow or value-range analysis proves the path is statically dead.
3. **Divergence scope:** Reaching `unreachable` diverges immediately—it never acts as a loop `break`/`continue` and never returns a value from the enclosing function.
4. **Thread and process propagation (`D-CON-9`):** On a worker thread, the panic propagates to the joining parent or enclosing `std.thread.scope` (canceling sibling tasks via `CancelToken` and re-panicking in the parent). On the main thread, on an unjoined thread, or under `panic=abort`, the process terminates with a non-zero exit code.
5. **`defer` cleanup (`D-CTL-6`):** Under the default `panic=unwind` strategy, enclosing `defer` blocks execute in LIFO order as the panicking thread unwinds; a nested panic inside `defer` aborts the process immediately. Under `panic=abort` (e.g., freestanding/`no_std` targets), `defer` blocks do not run and the trap halts immediately.

### Consequences

- **Soundness preserved in `release-fast`:** Exhaustiveness guards and post-check `unreachable` markers cannot silently fall through into UB under optimization.
- **Clean concurrency teardown:** Locks and regions guarded by `defer` are released cleanly before a worker panic propagates out of `std.thread.scope`.
- **Zero-overhead embedded option:** Freestanding builds targeting `panic=abort` pay zero unwinding table cost.