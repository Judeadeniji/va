# D-CON-15 — Backdrop

**Status:** Proposed (2026-12-21); three scope rulings Accepted (user-ratified 2026-12-21)
**Date:** 2026-12-21
**Supersedes:** D-CON-10
**Superseded by:** —

## Context

Cancellation and deadlines must be available from day one: adding a cancellation
parameter to blocking APIs later would break every caller. The earlier
`CancelToken` design (D-CON-10) had one cancellation mechanism but no unified
deadline model and no explicit rule for how cancellation propagates through
structured concurrency. A single value type that carries both cancellation and
deadlines, without hidden allocation or a timer thread, keeps blocking APIs
stable and consistent with Nyx's explicit-allocation and no-hidden-runtime
rules.

## Options considered

1. **Option A — `Backdrop` with a stack-linked chain** (proposed): a single
   cancellation/deadline value linked to its parent, with root-owned state only
   when cancellation must cross an unscoped spawn boundary. No allocation and no
   timer thread for the stack-linked forms.
2. **Option B — Keep `CancelToken` and add a separate deadline mechanism**:
   preserves the old name but creates two cancellation/deadline types and still
   leaves blocking API signatures unstable. Rejected by the ratified ruling that
   `Backdrop` replaces `CancelToken` entirely.
3. **Option C — Ambient task context / value bag with trace IDs**: implicit
   access to cancellation and per-call context. Rejected: violates Pillar 2 and
   Pillar 3 by hiding state and allocation, and makes call signatures unclear.
4. **Option D — Preemptive cancellation or a timer thread**: wakes blocked
   threads without cooperation. Rejected: skips `defer` cleanup, corrupts locks,
   and adds hidden runtime machinery.

## Decision

**Ratified scope (Accepted, user-ratified 2026-12-21):**

1. Backdrop is part of v0.1. Blocking APIs take one from day one so adding it
   later never breaks them.
2. The type is named `Backdrop`, in package `backdrop`. The error type is
   `BackdropError`.
3. `Backdrop` replaces `CancelToken` entirely. There is one cancellation type.

**Proposed details (2026-12-21; not yet ratified):**

- `backdrop.Backdrop` is a value. `backdrop.root()` is a static root.
- `with_deadline(instant)`, `with_timeout(duration)`, and `child()` produce
  stack values linked to their parent by pointer. No allocation and no timer
  thread.
- A linked backdrop may cross into `thread.scope` children only. Passing it to
  unscoped `thread.spawn` is a compile error. Unscoped spawn takes a root-owned
  backdrop from `with_cancel(alloc) -> (Backdrop, CancelSource) | AllocError`.
- A frame-local cancel form takes its node from the caller's own stack. No
  ambient "active frame".
- Blocking primitives register an intrusive waiter node on the backdrop, so
  cancel wakes them with no allocation. Deadlines use timed waits. Feasibility
  per target is listed below.
- `bd.check() -> void | BackdropError` with tags `.canceled` and
  `.deadline_exceeded`, and `bd.is_done() -> bool`.
- `defer src.close()` unlinks and cancels. Missing it is a compile error, using
  flow analysis (D-CTL-9).
- Documented costs: `check()` walks the chain and reads a monotonic clock.
  Cancellation is cooperative, so code that never blocks must call `check()`.
- No value bag and no trace IDs. Pass an explicit struct.
- `thread.scope` owns a backdrop and cancels it when a child panics, so
  siblings can stop early.
- The implicit join on unwind (D-CON-2) cancels the child's backdrop before
  joining.
- Blocking `std` functions take the backdrop as their first parameter. No
  `_ctx` twins.
- Examples use concrete channel types (D-CON-5), not `Channel(Job)`.

## Target feasibility

Design-level feasibility assessment for the proposed intrusive waiter nodes and
timed waits; each target's bring-up must verify the exact primitive.

| Target | Feasibility |
| --- | --- |
| `x86_64-linux-gnu` | Feasible. Linux futex waits support timeouts with `CLOCK_MONOTONIC`, and futex wake wakes intrusive waiters without allocation or a timer thread (direct syscalls per D-CMP-3). |
| `aarch64-linux-gnu` | Feasible. Same Linux futex and monotonic-clock path as `x86_64-linux-gnu`. |
| `x86_64-windows-msvc` | Feasible. Windows provides `WaitOnAddress`/`WakeByAddressSingle` for wait/wake plus timed condition-variable or waitable-object waits, with a monotonic clock, without heap allocation or a timer thread. |
| macOS (`libSystem` path, D-CMP-3; not a D-CMP-5 triple) | Feasible. `libSystem` timed waits and a monotonic clock support intrusive wakeups without allocation or a timer thread. |
| FreeBSD (`builtin.os.freebsd`; not a D-CMP-5 triple) | Feasible in principle via `_umtx_op` or pthread timed waits; requires target bring-up. |
| Freestanding | **Not feasible for deadlines/blocking waits**: no guaranteed OS clock source, wait primitive, or thread package (`thread` is hosted-only per D-STD-10). Proposal: freestanding gets no deadlines (open sub-question 1). |
| `wasm32` (`builtin.arch`; not a D-CMP-5 triple) | **Not feasible natively**: no OS blocking wait or timer without host imports; not a supported v0.1 hosted target. |

Any other hosted target with an OS timed wait and monotonic clock is feasible in
principle; targets lacking both are not.

## Pillar check

- **Pillar 1:** No allocation, no timer thread, documented `check()` cost.
- **Pillar 2:** Cancellation is an error value; the unwind exceptions are
  already listed.
- **Pillar 3:** No ambient allocation.
- **Pillar 4:** Error tags name the cause.

## Open sub-questions

**Proposed:**

1. Does `time.Instant` need a monotonic clock on every target, including
   freestanding? (Proposal: freestanding gets no deadlines.)
2. If v0.1 slips, is the fallback shipping cancellation first and deadlines
   after? (Proposal: keep both, revisit only if needed.)

## Consequences

- **Easier:** Blocking APIs are stable from day one; one value carries
  cancellation and deadlines; stack-linked backdrops need no allocation or
  timer thread.
- **Harder:** Blocking APIs take an explicit first parameter; cooperative code
  that never blocks must call `check()`; deadlines require a target timed wait
  and monotonic clock.
- **Supersession:** D-CON-10 is superseded. If the proposed details are
  ratified, D-CTL-9's must-consume checking extends to `CancelSource`
  (`defer src.close()`), and D-MEM-9's "one non-copyable type" note would need
  a matching amendment.
- **Open target limit:** Freestanding targets do not get deadline-backed
  blocking waits; `wasm32` would require host-provided wait/clock imports.

## References

- D-CON-2 — Spawning (implicit join on unwind)
- D-CON-5 — Message passing (concrete channel types)
- D-CON-8 — Structured concurrency (`thread.scope`)
- D-CON-10 — Cancellation via CancelToken (superseded)
- D-CON-12 — Thread Pool in std
- D-CTL-9 — Flow analysis
- D-MEM-9 — No Move Keyword / Affine Move Semantics
- D-STD-1 — Namespaces and naming
- D-STD-10 — Scope of v0.1
- [09 Standard library](../09-standard-library.md)
- [10 Concurrency](../10-concurrency.md)
