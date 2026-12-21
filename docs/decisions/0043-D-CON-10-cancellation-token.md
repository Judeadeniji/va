# D-CON-10 — Cancellation via CancelToken

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Thread cancellation needs a mechanism that allows blocked threads to wake immediately without preemptive thread killing (which would skip `defer` blocks and leave shared locks corrupted).

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Explicit CancelToken** (proposed) | Explicit, cooperative cancellation via CancelToken. Blocking std primitives (Channel, Condvar, sleep, I/O waits) accept a CancelToken and wake immediately returning error.Cancelled. | Prevents corrupted locks from skipped defer cleanup; threads wake cleanly via OS wait primitives (futex / WaitOnAddress / poll) and run normal defer cleanup on the error.Cancelled path; opt-in cancellation scope. | |
| **B — Preemptive thread killing** | Kill threads immediately on cancel. | Simple cancellation mechanism. | Skips defer blocks; leaves shared locks corrupted; violates "errors as values" and no hidden control flow. |
| **C — No cancellation** | No cancellation mechanism. | Simplest. | Blocked threads cannot be released on cancel; no way to implement timeout or cooperative cancellation. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Explicit, cooperative cancellation via CancelToken (never preemptive thread killing). Blocking std primitives (Channel, Condvar, sleep, I/O waits) accept a CancelToken and wake immediately returning error.Cancelled. Threads wake cleanly via OS wait primitives (futex / WaitOnAddress / poll) and run normal `defer` cleanup on the error.Cancelled path.

## Why

- Preemptive thread termination skips `defer` blocks and leaves shared locks corrupted (violating Nyx's safety guarantees).
- Passing an atomic CancelToken explicitly lets blocked threads wake cleanly via OS primitives.
- Consistent with "errors as values" — cancellation is an error (error.Cancelled).

## Consequences

- **Easier:** Clean cancellation with proper defer cleanup; no corrupted locks.
- **Harder:** Cancellation is opt-in via explicit CancelToken parameters; blocking primitives need to accept the token.

## Open questions

- None. Q-CON-3 is closed by this decision.

## Open sub-questions (resolved)

- **Q-CON-3 — Cancellation mechanism:** Resolved — explicit cooperative CancelToken; never preemptive thread killing.

**Note:** All open sub-questions are now resolved.