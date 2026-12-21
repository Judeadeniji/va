# D-ERR-10 — Errors Cross Threads by Value

**Status:** Proposed
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Error values need to cross thread boundaries via channels, mutex-protected state, and join results. Nyx needs to define how error tags and payloads behave across threads.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Errors cross by value with deterministic tag IDs** (proposed) | Error tags are plain integers with program-wide unique IDs assigned at compile/link time. Error payloads are plain copied data with no thread-local state or destructors. | Error values move across channels and join results identically to any other value type; no thread-local state; no destructors needed. | Tag IDs assigned at link time require whole-program view for error set completeness. |
| **B — Per-thread error tag counters** | Each thread maintains its own error tag counter. | Simple implementation per thread. | Error tags collide across threads; error identity breaks at thread boundaries; error payload copying becomes complex. |
| **C — Errors are not thread-safe** | Error values cannot cross thread boundaries; errors must be converted before threading. | Simplest to reason about. | Too restrictive; makes error handling across threads cumbersome; requires manual error serialization. |

## Decision

**Proposed (2026-12-20).** Error values cross threads by value with no special marshaling. Error tags are assigned deterministic, program-wide unique integer IDs at compile/link time rather than per-thread counters. Because error tags are plain integers and any error payload is plain copied data with no thread-local state or destructors, `T | E` moves across channels, mutex-protected state, and `join()` results identically to any other value type.

**Note:** A panicked task is observed at `join()` as `T | E` with a panic tag (D-ERR-13); panic itself is not a recoverable error value and there is no `recover()`.

**Amended 2026-12-21: see D-ERR-13.**

## Why

- Consistent with Nyx's "errors as values" and "no hidden control flow" principles.
- No thread-local state or destructors means error values behave identically across threads.
- Deterministic tag IDs ensure error identity is preserved across thread boundaries.

## Consequences

- **Easier:** Error handling across threads is identical to single-threaded error handling.
- **Harder:** Whole-program link-time assignment of error tag IDs required for complete error set analysis.

## Open questions

- None. Q-ERR-3 is closed by this decision.

## Open sub-questions (resolved)

- **Q-ERR-3 — Errors across threads:** Resolved — error values cross threads by value with deterministic program-wide tag IDs.

**Note:** All open sub-questions are now resolved.