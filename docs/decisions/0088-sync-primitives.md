# 0088: Sync primitives

Status: accepted and implemented 2026-12-29 (section 14 rulings of the
sync design approved by the user).

## Decision

`sync` provides `Mutex(T)`, `RwLock(T)`, `Frozen(T)`, bounded
`Channel(T)`, `UnboundedChannel(T)`, `BytesChannel`, `Once`,
`OnceValue(T)`, `Semaphore`, `WaitGroup`, and `Condvar`, beside the
atomics and `fence` from decision 0087.

- One uniform handle model: handles are must-consume, copying is a
  move, `share()` is the only way to get another handle (atomic
  refcount), `deinit()`/`close()` consume, forgetting a handle is a
  compile error. Storage comes from an explicit
  `mem.ThreadSafeAllocator` (`init`) or the page allocator
  (`init_page`); there is no hidden allocation and no buffer or
  static form in v1.
- Payloads are classified at type formation and at call sites:
  crossable values for `Mutex`/`RwLock`/`OnceValue`, transferable
  values for channel elements, deep-copyable values for `Frozen`.
  Containers (`List`, `Map`, `String`, `Bytes`) are rejected as
  channel elements and sync payloads until allocation handles make
  them transferable.
- Callback access (`with`, `write`, `read`, `wait_until`,
  `Frozen.read`) hands the callback a place or view that cannot
  escape: returning it, storing it through an outer address or a
  container, capturing it into an escaping closure, or passing it to
  a function the compiler cannot prove borrow-only are compile
  errors. Borrow-only summaries are transitive through named
  functions.
- `Frozen(T)` deep-copies into one allocation; `read` passes a
  `View(T)` whose slices are `[]const` recursively. Cyclic slice
  graphs are `FreezeError.Cyclic`.
- Blocking operations take `backdrop.Backdrop` first and return
  `BackdropError` when it is done; waiters park on stack waiter
  nodes with FIFO grant order per queue. `try_*` forms never block.
- `Once` retries after an initializer panic; semaphore over-release
  and WaitGroup misuse panic; re-entering a held primitive panics.
- Queued transferable channel elements are dropped when the last
  receiver goes away (sync handles decref, JoinHandle detaches,
  CancelSource closes, aggregates recurse).

## Deviations from the design draft

- `Sender.send` returns `?SendError(T)` (null on success) instead of
  `void | SendError(T)`, because error enums cannot carry payloads
  yet and the value must come back on failure. `BytesSender.send`
  returns `?BytesSendError` for the same reason.
- `BytesReceiver.recv` reports `BytesRecvError.TooSmall` without a
  payload; `needed()` returns the required size.
- Cancellation wakes a parked waiter within a bounded futex timeout
  slice (2 ms) rather than by direct backdrop notification.

## Safety

The no-UB promise is still not fully met overall; see
`docs/known-issues.md`. These primitives are designed so safe code
using them cannot construct a data race, use-after-deinit, or a
dangling callback place, and the proof and break programs in
`test/e2e/sync.t` cover the exact-counter, close/drain, frozen
isolation, and escape-rejection cases. Non-Linux targets are
unverified for the futex wait path.
