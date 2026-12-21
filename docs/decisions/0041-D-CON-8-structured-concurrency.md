# D-CON-8 — Structured Concurrency via `std.thread.scope`

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

In a non-RAII language where buffers and Region allocators are freed via `defer` at scope exit, detached threads borrowing stack data cause use-after-free bugs. Nyx needs a concurrency primitive that guarantees all child tasks join before scope exit.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — `std.thread.scope` as primary primitive** (proposed) | Provide `std.thread.scope` for structured concurrency alongside unscoped `spawn` restricted strictly to owned, non-borrowing values. Scope guarantees all child tasks join before the block exits and before outer `defer` cleanups run. | Prevents use-after-free from detached threads borrowing stack data; guarantees cleanup ordering; child tasks joined before `defer` runs. | Unscoped `spawn` restricted to owned values limits flexibility for fire-and-forget patterns. |
| **B — Only unscoped `spawn`** | No structured concurrency; all threads are detached spawn. | Simpler API surface. | Use-after-free bugs when threads borrow stack data that is cleaned up by `defer`. |
| **C — Structured concurrency with borrowing allowed** | `scope` allows borrowing stack data from parent. | More flexible patterns. | Violates Nyx's no-hidden-control-flow; requires lifetime tracking for borrowed references across threads. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Provide `std.thread.scope` as the primary concurrency primitive, alongside unscoped `spawn` restricted strictly to owned, non-borrowing values. `scope` guarantees all child tasks join before the block exits and before outer `defer` cleanups run.

## Why

- Prevents use-after-free bugs in safe code when buffers and Region allocators are freed via `defer` at scope exit.
- Guarantees cleanup ordering: child tasks joined before outer `defer` runs.
- Consistent with Nyx's "no hidden control flow" principle — no implicit task joining or lifetime extension.

## Consequences

- **Easier:** Safe concurrent code with automatic joining; no use-after-free from detached threads.
- **Harder:** Unscoped `spawn` restricted to owned values limits some concurrency patterns; explicit lifetime management for shared data.

## Open questions

- None. Q-CON-1 is closed by this decision.

## Open sub-questions (resolved)

- **Q-CON-1 — Structured concurrency (scope):** Resolved — `std.thread.scope` is the primary primitive; unscoped `spawn` restricted to owned values.

**Note:** All open sub-questions are now resolved.