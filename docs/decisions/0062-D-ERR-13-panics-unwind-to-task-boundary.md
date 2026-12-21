# D-ERR-13 — Panics unwind to the task boundary

**Status:** Accepted (user-ratified 2026-12-21) for the direction only
**Date:** 2026-12-21
**Supersedes:** D-CON-9 (re-adopted, revised), D-CON-14
**Superseded by:** —

## Context

D-CON-14 made panic terminate the process immediately without running `defer`,
and D-CTL-8 rejected unwinding because of its cost and hidden control flow.
D-CON-9 had earlier proposed that `join()` observe a child panic as a value,
but its original wording treated panic as an ordinary recoverable error.

The user-ratified direction is narrower than a general exception system: a
panic unwinds only to the boundary of its enclosing task, where it can be
observed at `join()`. A task boundary makes cleanup and observation explicit
without making panic recoverable inside the task.

## Decision

**Accepted (user-ratified 2026-12-21) for the direction only.**

1. A panic unwinds only to the enclosing task boundary, running `defer` blocks
   in LIFO order.
2. `join()` returns `T | E`, with a panic tag for a panicked task.
3. A panic in the main task, or in a task nobody joins, prints a backtrace and exits with code 101.
4. There is no `recover()`.
5. Freestanding targets have no task boundary, so a panic terminates.
6. Unwinding across `extern` calls is not allowed.
7. `unreachable` and failed safety checks are ordinary panics.

This settles the direction; exact unwind-table behavior and scope interaction
remain open sub-questions below.

### Proposed Pillar 2 amendment

**Proposed (2026-12-21), not Accepted.** Do not change D-VIS-2 until this
amendment is ratified:

> Panic is the one non-local exit. There are exactly two exceptions to "no
> hidden control flow":
>
> (a) A panic unwinds only to the task boundary and is observed only at `join`
> and at `thread.scope` exit.
>
> (b) When a task unwinds while holding an unconsumed `JoinHandle(T)`, the
> runtime implicitly joins that child before continuing to unwind. This join
> blocks the unwind.
>
> Nothing else is an exception.

## Consequences

- `defer` runs during task unwinding (D-CTL-6).
- `join()` observes a panicked task as `T | E` with a panic tag (D-CON-2);
  D-CON-9 is re-adopted, revised.
- Exit code 101 applies only to unrecovered panics, such as in the main task or
  a task nobody joins (D-RUN-4).
- Panic is no longer described as never crossing `join()` (D-ERR-10).
- Unwinding across `extern` calls is forbidden (D-ERR-4, D-SAF-3).
- `unreachable` and failed safety checks remain ordinary panics; the
  checked-trap rule in D-CTL-8 stands.
- D-CON-14 is superseded, and D-CTL-8's panic clause is superseded.

## Open sub-questions

- **What happens to a panic inside `std.thread.scope`?** (Proposal: the
  panicking task unwinds to its task boundary and its join returns the panic
  tag; the scope joins its remaining children and then propagates the panic,
  so no child task is left detached.)
- **Do unwind tables have a visible cost, and can `release-small` drop them?**
  (Proposal: yes, their size is reported in build size reports, and
  `release-small` may omit them, in which case panics terminate the process
  without running `defer` unwinding and the build mode documents that
  tradeoff.)
- **Can a destructor-free `defer` block itself panic during unwinding?**
  (Proposal: double panic terminates the process.)

## References

- D-CON-9 — Panics on join (superseded; re-adopted and revised here)
- D-CON-14 — Panics on join (revised) (superseded)
- D-CTL-6 — `defer` and `errdefer`
- D-CTL-8 — Runtime semantics of `unreachable`
- D-ERR-4 — Panics
- D-CON-2 — Spawning
- D-CTL-9 — Flow analysis
- D-ERR-10 — Errors Cross Threads by Value
- D-RUN-4 — Panics
- D-SAF-3 — Undefined behavior policy
- [00 Vision](../00-vision.md) — Pillar 2 and the proposed amendment
