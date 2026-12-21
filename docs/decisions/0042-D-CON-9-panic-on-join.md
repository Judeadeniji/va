# D-CON-9 — Panics on join

**Status:** Superseded by D-CON-14 (2026-12-20); panic behavior re-adopted, revised, in D-ERR-13 (2026-12-21).
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** D-ERR-13

## Context

When a thread joins another thread that is panicking, the joining thread should observe the panic as a recoverable T | E error rather than re-panicing, since the panic represents a broken soundness invariant.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Re-panic** | Parent thread re-panics when joining a panicking child, propagating the original panic. | Simple implementation; matches panic propagation in other languages. | Breaks soundness guarantees: a panic represents a broken invariant, not a recoverable error. |
| **B — Return T \| E error** | Join returns `T \| E` with a `panic` error tag (or `panic` error) instead of re-panicking. Parent thread can handle the error as a recoverable failure. | Maintains soundness guarantees; allows graceful error handling; aligns with "errors as values" principle. | Slightly more complex error handling path. |

## Decision

**Proposed (2026-12-20).** When a thread joins another thread that is panicking, the parent thread returns `T | E` with a `panic` error tag instead of re-panicking. The panic represents a broken soundness invariant, not a recoverable control flow mechanism.

## Why

- Panic represents a broken soundness invariant (Q-SAF-1, Q-SAF-5), not recoverable control flow.
- Returning `T | E` allows the parent to handle the error explicitly rather than forcing a panic that breaks soundness guarantees.
- Aligns with "errors as values" principle and prevents panic from being treated as recoverable control flow.

## Consequences

- **Easier:** Panic errors are explicitly handled as recoverable errors rather than forcing re-panic.
- **Harder:** Parent thread must handle panic as an error rather than allowing it to propagate.

## Open questions

- None. Q-CON-2 is closed by this decision.

## Open sub-questions (resolved)

- **Q-CON-2 — Panics on join:** Resolved — parent thread returns `T | E` with panic error tag instead of re-panicking.

**Note:** All open sub-questions are now resolved.