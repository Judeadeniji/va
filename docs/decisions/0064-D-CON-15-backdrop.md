# D-CON-15 — Backdrop

**Status:** Accepted (user-ratified 2026-12-21)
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
stable and consistent with VA's explicit-allocation and no-hidden-runtime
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

**Ratified details (user-ratified 2026-12-21):**

- `backdrop.Backdrop` is a value type; `backdrop.root()` is a static root.
- `with_deadline(instant)`, `with_timeout(duration)`, and `child()` produce
  stack values linked to their parent by pointer—zero heap allocation, zero
  background timer threads.
- Stack-linked `Backdrop` values may cross into `thread.scope` children only;
  passing a stack-linked `Backdrop` to unscoped `thread.spawn` is a compile
  error (unscoped `thread.spawn` requires `with_cancel(alloc) ->
  (Backdrop, CancelSource) | AllocError`).
- A frame-local `with_cancel()` takes its node from the caller's own stack—no
  ambient "active frame" lookup.
- Blocking primitives register an intrusive waiter node on the `Backdrop`;
  cancellation wakes waiters without allocation; deadlines use timed waits.
- `bd.check() -> void | BackdropError` (tags `.canceled` and
  `.deadline_exceeded`) and `bd.is_done() -> bool`.
- `defer src.close()` unlinks and cancels; missing `close()` on a
  `CancelSource` is a compile-time error enforced via `D-CTL-9` flow analysis.
- `check()` walks the parent chain and reads the monotonic clock;
  cancellation is cooperative—CPU-bound loops that never block must call
  `check()`.
- No untyped value bag and no trace/request IDs on `Backdrop`; pass explicit
  typed structs as parameters.
- `thread.scope` owns its own `Backdrop` and cancels it automatically when
  any child panics so sibling tasks stop early.
- The implicit join on unwind (`D-CON-2`) cancels the child's `Backdrop`
  before joining.
- Blocking stdlib functions take `backdrop.Backdrop` as their first parameter
  (no `std.` prefix per `D-STD-1`; no `_ctx` twin functions).
- Examples use concrete channel types (`D-CON-5`), not generic `Channel(Job)`.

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
| Freestanding | **Cancellation supported, deadlines not**: `backdrop.root()`, `child()`, stack `with_cancel()`, and `with_cancel(alloc)` are supported for cooperative cancellation. `with_deadline` and `with_timeout` require a hosted monotonic clock (`time.Clock`, `D-STD-8` / `Q-STD-3`) and are unavailable in freestanding builds. |
| `wasm32` (`builtin.arch`; not a D-CMP-5 triple) | **Not feasible natively**: no OS blocking wait or timer without host imports; not a supported v0.1 hosted target. |

Any other hosted target with an OS timed wait and monotonic clock is feasible in
principle; targets lacking both are not.

## Pillar check

- **Pillar 1:** No allocation, no timer thread, documented `check()` cost.
- **Pillar 2:** Cancellation is an error value; the unwind exceptions are
  already listed.
- **Pillar 3:** No ambient allocation.
- **Pillar 4:** Error tags name the cause.

## Open sub-questions (resolved)

Both sub-questions are resolved per the ratified ruling:

1. `--freestanding` targets support cancellation (`backdrop.root()`, `child()`, stack `with_cancel()`, and `with_cancel(alloc)`), while `with_deadline` / `with_timeout` require a hosted monotonic clock (`time.Clock`, `D-STD-8` / `Q-STD-3`) and are unavailable in freestanding builds.
2. Cancellation and deadlines ship together in `v0.1`; no fallback splitting is needed.

## Consequences

- **Easier:** Blocking APIs are stable from day one; one value carries
  cancellation and deadlines; stack-linked backdrops need no allocation or
  timer thread.
- **Harder:** Blocking APIs take an explicit first parameter; cooperative code
  that never blocks must call `check()`; deadlines require a target timed wait
  and monotonic clock.
- **Supersession:** D-CON-10 is superseded. D-CTL-9's must-consume checking
  extends to `CancelSource` (`defer src.close()`), and D-MEM-9's "one
  non-copyable type" note has been amended to include `CancelSource`
  (`JoinHandle(T)` and `CancelSource` are the non-copyable, must-consume
  types in v0.1).
- **Open target limit:** Freestanding targets support cooperative cancellation
  via `backdrop.root()`, `child()`, stack `with_cancel()`, and `with_cancel(alloc)`,
  but `with_deadline` and `with_timeout` require a hosted monotonic clock
  (`time.Clock`, `D-STD-8` / `Q-STD-3`) and are unavailable in freestanding
  builds. `wasm32` remains unsupported for deadline-backed blocking waits.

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
