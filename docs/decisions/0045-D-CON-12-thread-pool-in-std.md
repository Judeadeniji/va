# D-CON-12 — Thread Pool in std

**Status:** Accepted (2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Thread pools embed workload-specific policy choices (work-stealing, FIFO, queue bounds, backpressure) and require allocation strategies that conflict with Nyx's zero-hidden-allocator and zero-background-runtime design.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — No thread pool in std** (proposed) | Keep `std.thread` focused on OS threads, scope, Mutex/Condvar/RwLock, Channel, and CancelToken. Thread pools are external packages. | Keeps std minimal; avoids conflicting with zero-hidden-allocator design; aligns with "no background runtime" principle. | Users must add external packages for thread pools, increasing ecosystem fragmentation. |
| **B — Include thread pool in std** | Include `std.thread.pool` with work-stealing, FIFO, and backpressure options. | Provides ready-to-use thread pools; standardizes common pattern. | Embeds allocation policy choices that conflict with Nyx's explicit allocator design; adds runtime overhead for thread management. |
| **C — Deprecated thread pool** | Include deprecated thread pool that will be removed. | Allows existing code to migrate gradually. | Adds complexity to std; maintenance burden; not recommended. |

## Decision

**Accepted (2026-12-20).** Leave `std.thread` focused on OS threads, scope, Mutex/Condvar/RwLock, Channel, and CancelToken. Thread pools are external packages. `std.thread` remains minimal and aligned with zero-hidden-allocator and zero-background-runtime design principles.

## Why

- Thread pools embed workload-specific policy choices that conflict with Nyx's explicit allocator design (Q-MEM-2) and zero-background-runtime principle.
- Keeping std minimal maintains consistency with other std components (e.g., no async/await, no async/await).
- Users can add external thread pool packages without ecosystem fragmentation.

## Consequences

- **Easier:** std remains minimal and consistent with other std components; no background runtime.
- **Harder:** Users must add external thread pool packages for pool functionality.

## Open questions

- None. Q-CON-5 is closed by this decision.

## Open sub-questions (resolved)

- **Q-CON-5 — Thread pool in std:** Resolved — thread pools are external packages; std.thread remains minimal and focused.

**Note:** All open sub-questions are now resolved.