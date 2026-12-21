# D-CON-12 — Thread Pool in std

**Status:** Accepted (user-ratified 2026-12-21, amended)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Thread pools embed workload-specific policy choices (work-stealing, FIFO, queue bounds, backpressure) and require allocation strategies that conflict with Nyx's zero-hidden-allocator and zero-background-runtime design.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — No thread pool in std** (selected, amended) | Exclude general-purpose thread pools from `std`, forbid implicit background worker pools, and delegate pool policies to external packages built on `std` primitives. | Keeps std minimal; avoids conflicting with zero-hidden-allocator and zero-hidden-runtime design; preserves explicit control over thread lifetimes. | Applications requiring pools must pull in an external package; multiple competing community pool APIs (mitigated by standardized primitives and `Allocator`). |
| **B — Include thread pool in std** | Include `thread.pool` with configurable work-stealing, FIFO, and backpressure options. | Provides ready-to-use thread pools; standardizes common pattern. | Embeds workload-specific scheduling policies and internal allocation strategies that conflict with Nyx's explicit allocator model and zero-hidden-runtime principle. |
| **C — Deprecated thread pool** | Include a minimal or legacy/deprecated pool in std. | Allows existing code to migrate gradually. | Adds unnecessary standard-library surface area and maintenance overhead without meeting real workload tuning needs. |

## Decision

**Accepted (user-ratified 2026-12-21, amended).** Nyx provides **no general-purpose thread pool in `std`** and never spawns hidden background worker threads. `thread` remains focused on OS threads, `scope`, `Mutex`/`Condvar`/`RwLock`, `Channel`, and `CancelToken`, while general-purpose thread pools live in external packages. Closes Q-CON-5.

**Amended 2026-12-21: see D-CON-15.**

### Rules

- **No public `thread.pool` API:** The standard library excludes general-purpose thread-pool implementations, work-stealing schedulers, and workload-specific queue/backpressure policies.
- **No implicit background pools:** `std` never auto-starts or maintains a hidden global pool of background worker threads. All thread creation and lifetime management remain explicit.
- **Structured concurrency boundary (D-CON-8 reconciliation):** `thread.scope` spawns explicit, lexically bounded execution units that join deterministically before scope exit, without relying on a persistent background thread pool.
- **Lightweight task runtime boundary (D-CON-1 reconciliation):** This ruling forbids implicit `std` thread pools. If D-CON-1 adopts lightweight/M:N task scheduling, any underlying worker pool or scheduler must be explicitly instantiated with an explicit `Allocator` and explicit lifecycle — never hidden inside `std`.
- **Standardized building blocks:** `std` provides uniform primitives (`thread`, `Mutex`, `Condvar`, `RwLock`, `Channel`, `CancelToken`, and `Allocator`) so external pool packages compose cleanly across library boundaries.

## Why

- Thread pools embed workload-specific policy choices that conflict with Nyx's explicit allocator design (Q-MEM-2) and zero-background-runtime principle.
- Keeps `std` lean, deterministic, and consistent with other std components (no async/await, no hidden runtime).
- Allows applications to select or implement pool topologies tailored to their exact CPU, I/O, or latency requirements.

## Consequences

- **Easier:** `std` remains minimal and consistent with other std components; no background runtime or hidden worker threads.
- **Harder:** Applications requiring thread pools must pull in an external package, introducing the trade-off of multiple competing community pool APIs (mitigated by standardizing synchronization primitives and `Allocator` interfaces in `std`).

## Open questions

- None. Q-CON-5 is closed by this decision.

## Open sub-questions (resolved)

- **Q-CON-5 — Thread pool in std:** Resolved — thread pools are external packages; `thread` remains minimal and focused, with no implicit background pools.

**Note:** All open sub-questions are now resolved.
