# Concurrency

VA concurrency is structured and explicit: real OS threads, no hidden thread
pool, no async coloring.

## Spawn and join

```va
const thread = @import("thread")

fn work(): i32 {
  return 42
}

fn main(): i32 {
  const h = thread.spawn(work)
  const v = h.join()
  if @is_error(v) {
    return 1
  }
  return v
}
```

`thread.spawn` returns a `JoinHandle`. A handle is must-consume: it must be
joined or detached exactly once, on every path. Discarding it with `_ =` is
rejected. `join()` returns the value or a panic error if the child panicked,
so handle it like any error union.

Values are copied across threads, not moved. A type containing a mutable
pointer or slice cannot be passed to `spawn` in safe code.

## Scope

`thread.scope` spawns children that join deterministically before the scope
exits. Children may borrow only read-only, pointer-free data in safe code.
Scope is the default choice when the work is lexically bounded, because the
join cannot be forgotten.

## Backdrop

Cancellation is a `backdrop.Backdrop`, passed explicitly as the first
parameter of blocking functions. There is no global cancellation state.
Deadlines and close propagate through the backdrop tree.

Status note: thread spawn, join, scope, and backdrop runtime behavior are
implemented and tested. The wider sync and channel library surface arrives
with the standard library, which is not yet written.
