# D-CON-14 — Panics on join (revised)

**Status:** Proposed  
**Date:** 2026-12-20  
**Supersedes:** D-CON-9 (panic clause only)  
**Superseded by:** —  

## Context

D-CON-9 currently states that when a thread joins another thread that is panicking, the joining thread should observe the panic as a recoverable T | E error rather than re-panicking, since the panic represents a broken soundness invariant.

However, the core principle of Nyx's concurrency model (D-CON-8) is that panic is a fatal signal that terminates the process immediately, not a recoverable error. The current decision creates an inconsistency between the panic termination model and the structured concurrency model where threads join and errors are returned as values.

## Decision

1. **Panic terminates the process immediately:** A panic in any thread terminates the entire process with a non-zero exit status. The panic hook (`Q-RUN-4`) is invoked with a stack trace, and the process does not continue execution in any thread.

2. **Join semantics:** `std.thread.scope` and `join()` operations now return `T | E` **only** for errors that the worker thread explicitly returned as values (e.g., via `return error` or `errdefer`). Joining a thread that is panicking (whether it panics and terminates, or returns a panic error tag) is undefined behavior and does not return a value.

3. **Soundness preservation:** This decision preserves the "errors as values" principle (D-ERR-1) by ensuring that only explicit error values are returned from joins. Panic is not a value - it is a fatal termination signal.

4. **Thread failure without unwinding:** Worker thread panics terminate the process immediately without running `defer` blocks. There is no stack unwinding, no CancelToken propagation to sibling tasks, and no re-panicking in the parent thread. This eliminates the conflict with D-CON-9's requirement for error observation.

## Consequences

- **Soundness preserved:** Panic is a fatal signal, not a recoverable error. The "errors as values" model (D-ERR-1) remains intact.
- **Cleaner concurrency model:** No ambiguity about whether a panic should propagate to parent threads or be handled as a recoverable error.
- **Simpler implementation:** No need to handle panic propagation in join operations or maintain CancelToken propagation during panic unwinding.
- **Conflict with D-CON-9 resolved:** D-CON-9's current decision is incompatible with this model; D-CON-9 should be revised in a future decision to align with panic termination semantics.