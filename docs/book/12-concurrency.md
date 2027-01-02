# Concurrency

VA's concurrency model fits in one sentence: threads are operating system threads, you
spawn them explicitly, and you account for every one you spawn. There is no hidden
thread pool, no background runtime, and no `async`/`await` coloring functions into two
kinds. A function that blocks blocks its own thread, and every other thread carries on.
That simplicity is deliberate. When a program misbehaves, the threads in it are the
threads you wrote.

This chapter covers spawning and joining threads, structured scopes, cancellation
with the `backdrop` package, atomics from the `sync` package, and
`thread.parallel_chunks`, and the blocking synchronization
primitives: mutexes, read-write locks, frozen values, channels,
once, semaphore, wait groups, and condition variables.

Status note: the thread runtime exists on Linux x86_64 and aarch64
today. On Windows, macOS, WASI, and freestanding targets,
`thread.spawn`, `thread.scope`, and `thread.parallel_chunks` are
compile errors naming the target, so the examples in this chapter check and run on Linux and
are rejected plainly elsewhere until those runtimes land. Declaring
the targets in `[targets] supported` (chapter 13) makes that
visible on any machine. Debug builds also honor the test hook
`VA_SPAWN_FAIL_AFTER=<n>`: the first `n` spawns proceed and every
later spawn fails to start, which is how the spawn failure cleanup
above is tested. Release builds do not read the variable.

## Spawning a thread

Import the `thread` package and call `thread.spawn` with a function. It returns a join
handle:

```va
const fmt = @import("fmt")
const thread = @import("thread")
const io = @import("io")

fn work(): i32 {
    return 42
}

fn main(): void | io.IoError {
    const h = thread.spawn(work)
    const result = h.join()
    if @is_error(result) {
        fmt.println("child panicked")?
        return
    }
    fmt.println("{}", [result])?
    return
}
```

Output:

```text
42
```

`thread.spawn(work)` starts `work` on a new OS thread, one thread per spawn, a 1:1
mapping. The handle `h` is a `thread.JoinHandle(i32)`, parameterized by the child's
return type. `h.join()` waits for the child to finish and returns `i32 |
thread.PanicError`: either the value the child returned, or an error if the child
panicked. The `@is_error` check narrows the union, the same pattern as any error union
from Chapter 4. In the branch where `@is_error(result)` is false, `result` is the plain
`i32`.

A non-capturing closure works as the spawned function too: `thread.spawn(fn(): i32 { return 42 })` behaves exactly like spawning a named function with that body.

`thread.spawn` also accepts an argument tuple for a named function, delivered to the
child by copy or move under the same rules as captures:

```va
const fmt = @import("fmt")
const thread = @import("thread")
const io = @import("io")

fn add_one(n: i32): i32 {
    return n + 1
}

fn main(): void | io.IoError {
    const h = thread.spawn(add_one, [41])
    const result = h.join()
    if @is_error(result) {
        fmt.println("child panicked")?
        return
    }
    fmt.println("{}", [result])?
    return
}
```

Output:

```text
42
```

The tuple is checked against the spawned function's parameters, exactly like a direct call's arguments: literals in it take the parameter types, so `thread.spawn(count_chunk, [2])` passes an `i64` literal to an `i64` parameter with no conversion written, and a tuple with the wrong number of values or a value of the wrong type is a compile error naming the mismatch. A function that takes arguments needs its tuple; omitting it is also a compile error.

## Panics stop at the thread boundary

A panic in a child thread does not take down the parent. It unwinds the child, runs its
deferred cleanup, and surfaces at `join()` as the error case:

```va
const fmt = @import("fmt")
const thread = @import("thread")
const io = @import("io")

fn boom(): i32 {
    panic("child failed")
}

fn main(): void | io.IoError {
    const h = thread.spawn(boom)
    const result = h.join()
    if @is_error(result) {
        fmt.println("child panicked, parent alive")?
        return
    }
    fmt.println("{}", [result])?
    return
}
```

Output:

```text
child panicked, parent alive
```

The parent decides what a child panic means: log it, retry, substitute a default, or
fail. Nothing is silently swallowed, because `join()` forces you to look at the result
union. A panic in the main thread, by contrast, ends the process with exit code 101.

## Handles must be consumed

A join handle is a must-consume value. Every path through your function must finish it
exactly once, by joining it or detaching it. Dropping it on the floor is a compile
error:

```va-fragment
const thread = @import("thread")

fn work(): i32 {
    return 42
}

fn main(): i32 {
    const h = thread.spawn(work)
    return 0
}
```

```text
error[E0501]: `h` is never finished on the exit path. Finish this
thread.JoinHandle(i32) exactly once using one of:
`join(self: thread.JoinHandle(T)): T | thread.PanicError`;
`detach(self: thread.JoinHandle(T)): void`, or transfer it to the
caller by returning it
```

The rule follows the handle into aggregates. A struct, tuple, optional, or union
containing a must-consume handle moves as a whole when it is copied, passed, or
returned, so the original cannot be used afterwards. Taking one handle out of an
aggregate and then copying the whole aggregate is also rejected, because the copy
would duplicate the taken handle. Copying a handle out of a slice, array, or
pointer element is rejected for the same reason. Reading plain fields first, and
borrowing a handle inside an aggregate (for example signalling a cancel source)
more than once before finishing it, stay legal.

Discarding the handle explicitly does not help. `_ = thread.spawn(work)` is rejected
with the same diagnostic: a thread you cannot account for is exactly what the rule
exists to prevent.

`detach()` is the explicit fire-and-forget. The child keeps running independently, and
you give up the right to its result and its panic:

```va
const fmt = @import("fmt")
const thread = @import("thread")
const io = @import("io")

fn work(): void {
    return
}

fn main(): void | io.IoError {
    const h = thread.spawn(work)
    h.detach()
    fmt.println("detached")?
    return
}
```

Output:

```text
detached
```

Detach sparingly. A detached thread that panics has nowhere to report to, and a detached
thread still running at process exit is cut off mid-work. Joining is the default;
detaching is a decision.

Using a handle after finishing it is also an error. Join after detach, or join twice,
and the compiler stops you:

```text
error[E0502]: `h` was already finished with, so this
thread.JoinHandle(i32) cannot be used again
```

## What crosses between threads

Values are copied between threads, not shared. A child gets its own copy of what it is
given, so there is no data race to construct in safe code: two threads never hold
mutable aliases to the same memory unless you go through `unsafe` (Chapter 13) or a
synchronization primitive.

A closure may capture values into an unscoped spawn when every capture moves by copy:
scalars, aggregates of scalars, and synchronized handles (below). The capture
environment is copied into the spawn, so your frame may return before the child runs.
Capturing a must-consume handle consumes it, exactly like passing it as an argument:
clone first if you need to keep one. That includes the resource handles:
an `fs.File`, an `fs.FileReader`, an `fs.FileWriter`, and a
`process.Child` may be passed as a spawn argument or captured by a
spawn or `thread.scope` child closure, and the child finishes the
handle on its thread.

```va
const fmt = @import("fmt")
const fs = @import("fs")
const backdrop = @import("backdrop")
const thread = @import("thread")
const io = @import("io")

fn close_it(f: fs.File): void {
    _ = f.close()
    return
}

fn main(): void | io.IoError | error {
    const f = fs.open(backdrop.root(), "/etc/hosts")?
    const h = thread.spawn(close_it, [f])
    _ = h.join()
    fmt.println("closed by the child")?
    return
}
```

Output:

```text
closed by the child
```

Spawn has no error channel: `thread.spawn` always returns a join
handle, and if starting the child fails, `join()` reports that
failure as a panic-tagged result. The handles you moved in are not
handed back. Instead, the compiler generates cleanup for each spawn
site: if starting the child fails, the parent finishes every
must-consume argument and capture exactly once before `spawn`
returns, arguments first and then captures. A file or stream is
closed and any close error is discarded, because there is nowhere
for it to go. A child process is killed with SIGKILL and reaped, so
cleanup never waits for a process that may run for a long time. A
join handle is detached. A cancel source is closed, which cancels
its backdrop; an owned backdrop is released, and only the final
release cancels. A sync handle is finished with its own `deinit`, so
closing a sender wakes a receiver with a closed channel instead of
leaving it blocked. Cleanup runs on the spawning thread, so a spawn
that fails can block briefly while it finishes what you moved in,
and the side effects above are visible even though no child ran.

Some routes still cannot preserve the obligation and are rejected
with error E0518 (E0517 for channel formations), including inside
`unsafe`, because `unsafe` asserts synchronization and cannot assert
an obligation away:

- Returning a file, stream, or child from a spawned child. A parent
  that detaches instead of joining would strand the returned handle
  unfinished. Open the file or spawn the process in the parent, or
  pass the handle into the child.
- Sending one through a channel or storing one in a synchronization
  payload. A queued handle can be discarded when a receiver closes,
  and one returned in a send error can be forgotten.
- Capturing one into `thread.parallel_chunks`, or using one as a
  parallel element. The workers share the value, so no single worker
  owns the obligation.
- Moving a must-consume handle that sits inside a slice or behind a
  pointer. That storage does not own the handle, so cleanup cannot
  finish it exactly once. Pass the handle itself, or a struct or
  tuple holding it in a named field.
- Spawning a function value whose captures are not visible at the
  spawn site, for example one that arrives through a parameter.
  Cleanup cannot finish captures it cannot see. Spawn a named
  function or a closure literal.

What still cannot cross unscoped is anything that points into your frame or into
mutable storage another thread could write: a `var`, a slice, a pointer, or a
frame-bound view such as `backdrop.Backdrop`. The compiler rejects those at the spawn
site and names the field or binding that cannot cross. Inside `thread.scope` the frame
outlives the child, so borrowing captures are allowed there under the rules below.

## Structured concurrency with thread.scope

Most spawns are not independent. A function fans work out to children and needs the
results before it can continue. `thread.scope` is a block that makes that structure
explicit: children spawned inside the scope are joined before the scope exits, so no
child outlives the block that created it.

```va
const fmt = @import("fmt")
const thread = @import("thread")
const io = @import("io")

fn left(): i32 {
    return 40
}

fn right(): i32 {
    return 2
}

fn main(): void | io.IoError {
    thread.scope {
        const a = thread.spawn(left)
        const b = thread.spawn(right)
        const ra = a.join()
        const rb = b.join()
        if @is_error(ra) {
            fmt.println("left panicked")?
            return
        }
        if @is_error(rb) {
            fmt.println("right panicked")?
            return
        }
        fmt.println("{}", [ra + rb])?
    }
    return
}
```

Output:

```text
42
```

Both children start before either is joined, so they run in parallel. The scope
guarantees they are done when the block ends, on every exit path. That guarantee is what
makes borrowing safe inside a scope: a child may read `const` bindings from the
enclosing frame whose type contains no pointer or slice, and `str` values that refer to
static data, because the frame is still alive while the child runs.

```va
const fmt = @import("fmt")
const thread = @import("thread")
const io = @import("io")

fn main(): void | io.IoError {
    const base = 40
    const label: str = "answer"
    thread.scope {
        const h = thread.spawn(fn(): i32 { return base + 2 })
        const result = h.join()
        if @is_error(result) {
            fmt.println("panicked")?
        } else {
            fmt.println("{} {}", [label, result])?
        }
    }
    return
}
```

Output:

```text
answer 42
```

Borrowing captures like `base` and `label` are accepted here because the scope joins
the child before they can go away. Anything mutable, or containing a pointer or slice,
still crosses by copy or not at all in safe code. When in doubt, structure the fan-out
as a scope: it is the form the compiler can reason about best.

## What may cross to another thread

The crossing rules below are how safe code avoids constructing a
data race through shared mutable storage. That is not a zero-UB
claim: safe VA code can still double free and use freed memory
through manual allocator ownership (chapter 8). A value may cross to a child
thread only when every byte reachable from it is copied with no
mutable storage behind it, is immutable static data, is transferred
once, or is internally synchronized. In practice:

- Scalars, and structs, tuples, arrays, unions, and optionals made
  only of crossable parts, cross by copy. Private fields count.
- Inside `thread.scope`, a child may capture `const` bindings of
  crossable type and `str` values that refer to static data (a
  literal or a module `const`). Capturing a `var`, a slice (even
  `[]const`, because a mutable alias may exist elsewhere), a
  pointer, a container, or a struct containing any of those is a
  compile error, whether the child reads or writes. That is what
  stops a parent write racing a child read.
- Allocator thread-safety lives in the type: concrete thread-safe
  allocator types cross, the erased `mem.Allocator` does not. A
  `mem.heap.Gpa` owner may move into a child once, and the child then
  owes its deinit; sharing a Gpa goes through
  `gpa.thread_safe_allocator()` views while one thread keeps the
  owner and deinits it after the children join. `mem.heap.Fixed`,
  `mem.heap.Arena`, `mem.heap.DebugAllocator`, and
  `testing.FailingAllocator` owners are single-threaded and do
  not cross in safe code, by move or by capture, and neither does
  a plain `mem.Allocator` view taken from a Gpa, because its
  thread-safety class is not in the type.
- Internally synchronized standard library types cross by move:
  `backdrop.OwnedBackdrop` and `backdrop.CancelSource` are the
  current members. They are declared `#[synchronized]` in the
  standard library, and the compiler validates the complete safe
  interface at the declaration: every field private, no method
  returning a pointer, slice, or reference into internal state, and
  every public method either internally synchronized or touching
  no shared state. A method the compiler cannot classify fails the
  declaration and is named, so adding a method that exposes
  internals loses transferability loudly in the same build.
  Membership is never inferred from a type's shape, and in this
  version a user type cannot claim `#[synchronized]`: the attribute
  is standard-library-only and is rejected plainly elsewhere.
  Clone an `OwnedBackdrop` before capture if the parent keeps one;
  `CancelSource` has no clone, so moving it moves the one
  cancelling authority. Both also move through channels. The
  `Backdrop` view is not a member: it stays frame-bound, cannot be
  captured into an unscoped spawn, and cannot be stored in a
  channel. Send an `OwnedBackdrop` and derive the view per call.
- A function type does not show what the function captures, so a
  function value may cross only when the compiler knows its
  captures: a named function, or a closure literal whose captures
  pass the same check. A function value arriving through a
  parameter or a struct field is rejected in safe code.
- The child's return value crosses back through `join()` under the
  same rule, so returning a slice is rejected at the spawn site.
- An `fs.File`, `fs.FileReader`, `fs.FileWriter`, or `process.Child`
  never crosses in this version, in
  either direction and including inside a struct, tuple, optional,
  or error union, for the failure-cleanup reason above. This is a
  current limitation, not a claim that handles are inherently
  thread-bound.
- Mutable module globals require `unsafe` at every access,
  including inside a named function a child calls, so indirect
  calls cannot launder a global access into safe code.

The error names the fix: copy the data into the child, share it
through a synchronized type, or wrap the spawn in `unsafe` if you
have arranged the synchronization yourself. Races through `unsafe`
or FFI are undefined behavior. Atomics, mutexes that own their
data, frozen read-only values, and channels are the synchronized
types, covered next. The no-UB promise is not met yet; the status
note at the end says where the remaining gaps are.

## Atomics

The `sync` package provides concrete atomic types: `AtomicBool`,
`AtomicU8`, `AtomicU32`, `AtomicU64`, `AtomicUsize`, `AtomicI32`,
`AtomicI64`, `AtomicIsize`, and `AtomicPtr`. There is no generic
atomic and no lock fallback: every operation is one hardware atomic
instruction, and an atomic the target cannot do lock-free is a
compile error. Constructors are `sync.atomic_bool(...)`,
`sync.atomic_i64(...)`, and so on, one per type.

An atomic must stay at one address while threads use it. Declare it
as a `var`, bind `const shared = &counter`, and let `thread.scope`
children capture `shared`. Every child then operates on the same
object, and the scope joins them before `counter` can go away.
Capturing or copying the atomic value itself makes a separate
atomic object, so it does not share updates. An unscoped spawn
cannot take the pointer, because nothing would join the child
before the atomic's storage ends.

```va
const fmt = @import("fmt")
const sync = @import("sync")
const thread = @import("thread")
const io = @import("io")

fn main(): void | io.IoError {
    var counter = sync.atomic_i64(0)
    const shared = &counter
    thread.scope {
        const a = thread.spawn(fn(): void { _ = shared.fetch_add(21, sync.Ordering.acq_rel) })
        const b = thread.spawn(fn(): void { _ = shared.fetch_add(21, sync.Ordering.acq_rel) })
        _ = a.join()
        _ = b.join()
    }
    fmt.println("{}", [counter.load(sync.Ordering.acquire)])?
    return
}
```

Output:

```text
42
```

Every operation takes an explicit `sync.Ordering`: `relaxed`,
`acquire`, `release`, `acq_rel`, or `seq_cst`. There is no default.
Write the ordering as a variant at the call site, as above, so the
compiler can reject an ordering that is invalid for that operation:
a load cannot be `release`, a store cannot be `acquire`, a relaxed
`sync.fence(...)` orders nothing and is rejected, and a
compare-exchange failure ordering cannot be stronger than its
success ordering. Passing an ordering stored in a variable is also
rejected, because the compiler could not check it.

The operations are `load`, `store`, `swap`, `compare_exchange` and
`compare_exchange_weak` (returning `[old_value, succeeded]`),
`fetch_add`, `fetch_sub`, `fetch_and`, `fetch_or`, and `fetch_xor`
on the integer types, `fetch_and`/`fetch_or`/`fetch_xor` on
`AtomicBool`, and byte-offset `fetch_add`/`fetch_sub` on
`AtomicPtr`, which stores a `?*u8`. Fetch operations return the old
value. `sync.fence(ordering)` orders memory accesses around a
point without touching a particular atomic.

Each `fmt.println` and `fmt.eprintln` call is also synchronized:
the whole line, including its newline, is written as one unit, so
lines from concurrent threads do not interleave. Arguments are
evaluated before the output lock is taken, so a nested `println`
inside an argument cannot deadlock. `fmt.print`, `fmt.eprint`, and
writing to a general `io.Writer` are not synchronized for you;
that remains the caller's problem.

## Mutexes, frozen values, and channels

The blocking primitives in `sync` share one handle model. A handle
is must-consume: copying it moves it, `share()` is the only way to
get another handle, and `deinit()` or `close()` finishes one
exactly once. Forgetting a handle is a compile error. Storage comes
from an explicit thread-safe allocator (`init`) or the page
allocator (`init_page`); nothing allocates hiddenly. Blocking
operations take a `backdrop.Backdrop` first and return
`BackdropError` when it is done. The `try_*` forms never block.

`Mutex(T)` owns its value. `with` hands your callback a place
(`*T`) that is safe to dereference inside the callback and cannot
escape it: returning it, storing it somewhere outer, or passing it
to a function the compiler cannot prove borrow-only are compile
errors.

A must-consume handle cannot be the payload of `Mutex(T)`,
`RwLock(T)`, `OnceValue(T)`, `Frozen(T)`, or `View(T)`, and neither
can a type that contains one. Forming `sync.Mutex(fs.File)` is
rejected with error E0517, including inside an `unsafe` block,
because the payload is copied out when it is read and discarded
when the primitive is deinitialized, so the obligation to finish
each handle exactly once cannot be preserved. Keep the handle in
its own named binding and finish it explicitly, and share plain
data through the primitive instead. This is a current limitation.

```va
const sync = @import("sync")
const backdrop = @import("backdrop")
const fmt = @import("fmt")
const mem = @import("mem")
const io = @import("io")

fn run(): i32 | mem.AllocError | backdrop.BackdropError | io.IoError {
    const counter = sync.Mutex(i64).init_page(41)?
    defer counter.deinit()
    counter.with(backdrop.root(), fn(n: *i64): void {
        *n = *n + 1
        return
    })?
    fmt.println("{}", [counter.get(backdrop.root())?])?
    return 42
}

fn main(): i32 {
    const r = run()
    if @is_error(r) { return 1 }
    return r
}
```

Output:

```text
42
```

Share a handle with `counter.share()` before spawning a
`thread.scope` child, and let each child `deinit()` its share.
Status note: in this version `sync` handles cross into scope
children, where the scope joins them before the frame ends, but
capturing one into an unscoped `thread.spawn` is rejected. That
rejection currently names a private implementation type instead of
explaining the scope rule, which is a diagnostic bug; the fix on
your side is to use `thread.scope` for shared primitives, or move
an `OwnedBackdrop` or `CancelSource` when the child must be
unscoped. `RwLock(T)` is the same shape with
`read` (the callback gets a copy), `write` (the callback gets the
place), and writer preference. Re-entering a primitive you already
hold panics instead of deadlocking.

`Frozen(T)` deep-copies a value into one allocation. `read` passes
a `View(T)` whose slices are `[]const` all the way down, so readers
need no lock and cannot mutate or keep the view. Cyclic slice
graphs are rejected with `FreezeError.Cyclic` at freeze time.

Channels move values between threads. `Channel(T).init_page(n)`
returns a sender and a receiver pair; `send` returns `null` on
success or a `SendError(T)` carrying your value back, and `recv`
returns the value or `RecvError.Closed` once every sender is gone
and the queue is drained. `UnboundedChannel(T)` allocates per
message instead of blocking on capacity. `BytesChannel` copies byte
messages up to a fixed maximum. Container values such as
`collections.List(T)` cannot be channel elements or mutex payloads
yet; send elements, use `BytesChannel`, or share a `Frozen`
snapshot. A file, file stream, or child process cannot be a channel element
either: `sync.Channel(fs.File)`, `sync.Channel(fs.FileReader)`,
`sync.Channel(fs.FileWriter)`, `sync.Channel(process.Child)`,
and the matching `Sender`, `Receiver`, `UnboundedChannel`, and
`SendError` forms are rejected with error E0517, because a file,
stream, or child left queued when the receiver closes would be discarded
without being finished, and one returned in a send error could be
forgotten. Handles that are finished when a queued value is
dropped, such as `backdrop.CancelSource` and
`backdrop.OwnedBackdrop`, can be sent: `sync.Channel(backdrop.CancelSource)`
is supported. Keep each file, stream, or child in its own named binding and
finish it explicitly, or move it into a spawned child as an
argument or capture, where spawn failure cleanup preserves the
obligation.

The same obligation rule limits where a file, stream, or child can be kept
on one thread. A retained optional or error-union binding, a
parameter or struct field wrapping the handle in an optional or
error union, and heap slice or pointer storage (including
allocating that storage with `mem.alloc_slice(fs.File, ...)` or
`mem.create(fs.File, ...)`) are rejected with error E0518,
including inside `unsafe`, because none of those forms creates a
tracked obligation: the handle could be forgotten there or copied
out and finished twice. What stays legal is the transient form:
a fallible constructor result extracted immediately with `?` or
`switch`, a helper returning that fallible result for the caller
to extract, passing the bare handle by value to a helper that
finishes it, handing a child back inside a payload such as
`process.WaitOutcome` for the caller to finish, and a plain
struct or tuple field finished through the aggregate. Extract
first, then keep the bare handle in its own named binding.

The rest of the surface, with the exact constructor shapes:
`Mutex(T)` also has `get(bd)`, `set(bd, value)`,
`replace(bd, value)`, and `try_with(f)`. `RwLock(T)` also has
`get(bd)`, `set(bd, value)`, `try_read(f)`, and `try_write(f)`.
`Frozen(T).freeze(alloc, value)` and `Frozen(T).freeze_page(value)`
return `Frozen(T) | sync.FreezeError`. `Once.init_page()` and
`OnceValue(T).init_page()` pair with `call(bd, f)` and
`get_or_init(bd, f)`; `Once` also has `is_done()`.
`Semaphore.init_page(permits, max)` pairs with `acquire(bd)`,
`try_acquire()`, `release()`, and `available()`.
`WaitGroup.init_page()` pairs with `add(n)`, `done()`, `wait(bd)`,
and `try_wait()`. `Condvar.init_page()` pairs with
`Mutex.wait_until(bd, cond, pred)`: `signal()` wakes one waiter,
`broadcast()` wakes all of them. Every handle above also has
`share()` and `deinit()`, and an `init(alloc, ...)` form taking a
thread-safe allocator where `init_page` is shown. `Once` and
`OnceValue(T)` run an initializer exactly once, retrying after an
initializer panic. `Semaphore` bounds concurrency and panics on
over-release. `WaitGroup` waits for a count to reach zero.

A channel between scope children looks like this. The sender moves
into the child and closes there; the receiver stays in the parent
and is finished by the deferred `deinit()`:

```va
const sync = @import("sync")
const backdrop = @import("backdrop")
const thread = @import("thread")
const fmt = @import("fmt")

fn main(): void | error {
    const pair = sync.Channel(i32).init_page(2)?
    const tx = pair.0
    const rx = pair.1
    defer rx.deinit()
    var got: i32 = 0
    thread.scope {
        const h = thread.spawn(fn(): void {
            const sent = tx.send(backdrop.root(), 42)
            _ = sent
            tx.close()
            return
        })
        const r = rx.recv(backdrop.root())
        if !@is_error(r) { got = r }
        _ = h.join()
    }
    fmt.println("{}", [got])?
    return
}
```

Output:

```text
42
```

`UnboundedChannel(T).init_page()` takes no capacity and returns
the same sender and receiver pair. `BytesChannel.init_page(capacity, max_message)`
returns a `BytesSender` and `BytesReceiver`; its `recv(bd, buf)`
copies into your buffer and returns the byte count.

## Parallel chunks

`thread.parallel_chunks` transforms one slice into another in
parallel. Workers share the read-only input, each receives a
disjoint output chunk, and the caller waits for every worker
before returning. No thread pool is kept.

```va
const fmt = @import("fmt")
const thread = @import("thread")
const io = @import("io")

fn double_chunk(input: []const i32, output: []i32): void {
    var i: usize = 0
    while i < input.len {
        output[i] = input[i] * 2
        i = i + 1
    }
    return
}

fn main(): void | io.IoError {
    const input = [1, 2, 3, 4]
    var output = [0, 0, 0, 0]
    const r = thread.parallel_chunks(i32, i32, input[0..4], output[0..4], 2, double_chunk)
    if @is_error(r) {
        fmt.println("worker panicked")?
        return
    }
    fmt.println("{} {} {} {}", [output[0], output[1], output[2], output[3]])?
    return
}
```

Output:

```text
2 4 6 8
```

The element types are generic, and both must be safe to cross
threads under the rule above: an element containing a slice,
pointer, string view, container, or function value is rejected,
because it could alias storage outside its chunk. The worker must
be a named function or a closure literal whose captures are safe
to share; a function value from a parameter or field is rejected.

The defined cases are part of the contract:

- `input.len != output.len` panics before any worker starts.
- Overlapping input and output storage panics before any worker
  starts, including partial overlap.
- Empty input succeeds without calling the worker.
- `workers == 0` runs the worker once on the calling thread. A
  panic there propagates as a panic, because there is no worker
  boundary to catch it.
- With `workers >= 1`, every chunk runs on a worker thread. A
  worker panic is returned as `thread.PanicError.Panicked` after
  all workers have been joined; output chunks that finished keep
  their writes. More workers than elements behaves as one chunk
  per element.

## Cancellation with backdrop

Joining answers "wait until it finishes". The other question is "ask it to stop". VA's
answer is the `backdrop` package. A backdrop is a cancellation signal that flows down a
tree: a parent backdrop can be cancelled, and every child derived from it sees the
cancellation. Blocking functions take a backdrop as their first parameter by convention,
so cancellation is visible in every signature that can block, the same way an allocator
is visible where memory is taken.

The root backdrop is never cancelled. It is what `main` hands down when nothing above it
can ask it to stop:

```va
const fmt = @import("fmt")
const backdrop = @import("backdrop")
const io = @import("io")

fn main(): void | io.IoError {
    const bd = backdrop.root()
    const child = bd.child()
    fmt.println("{} {}", [bd.is_done(), child.is_done()])?
    return
}
```

Output:

```text
false false
```

`bd.child()` derives a child backdrop. Cancelling a parent cancels its children;
cancelling a child does not affect the parent. A `Backdrop` is a non-owning view: it
is copyable within its frame, it is what blocking functions take first, and it has no
`clone()` because copying the view is already the cheap form of sharing.

The view is frame-bound, and the compiler enforces that by type,
at any depth. A `Backdrop`, or a struct, tuple, array, optional,
or union containing one, cannot be returned, stored in an
aggregate or a global, put in a container or on the heap, sent
through a channel, captured by a closure or an unscoped spawn, or
passed to an `extern` function. Each of those sinks is error
`E0511` naming the fix. What stays legal is the downward flow:
local use, passing the view as an argument to a callee, capturing
it in a `thread.scope` child, and handing it to joined
`parallel_chunks` workers. Returning a plain value derived from
the view, such as `bd.is_done()`, is fine.

```va-fragment
const backdrop = @import("backdrop")

fn bad(): backdrop.Backdrop {
    return backdrop.root()
}
```

```text
error[E0511]: a `backdrop.Backdrop` view is frame-bound and cannot be returned from a function. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
```

To get a backdrop you can cancel, call `backdrop.with_cancel(alloc)`. The node behind
the backdrop is allocated from `alloc`, so the call can fail: it returns
`[backdrop.OwnedBackdrop, backdrop.CancelSource] | mem.AllocError`. The first element
is the owned handle, the second is the cancel source you keep. Derive the view to hand
out with `owned.backdrop()`, per call or into a local. Both handles are must-consume
values, like a join handle: close each exactly once. `src.cancel()` fires the signal
but does not consume the source; `src.close()` finishes it and cancels immediately.

```va
const fmt = @import("fmt")
const backdrop = @import("backdrop")
const mem = @import("mem")

fn main(): void | error {
    var storage: [512]u8
    var fixed = mem.heap.fixed(storage[0..512])
    defer unsafe { fixed.deinit() }
    const pair = backdrop.with_cancel(fixed.allocator())?
    const owned = pair.0
    const src = pair.1
    const bd = owned.backdrop()
    const before = bd.is_done()
    src.cancel()
    const after = bd.is_done()
    src.close()
    owned.close()
    fmt.println("before {} after {}", [before, after])?
    return
}
```

Output:

```text
before false after true
```

Children derived before the cancel see it too: a child created with `bd.child()` before
`src.cancel()` reports `is_done()` as true afterwards.

Forgetting either handle is the same must-consume error as forgetting a join handle,
naming `backdrop.OwnedBackdrop` or `backdrop.CancelSource`. If you do not need to
cancel explicitly, defer both closes right after creation: each handle is then finished
on every exit path, and the final owned close cancels.

Note the shape of the cancel program: the results are captured in `const`s and printed
after the closes. That is not a style choice. A `?` between creating a handle and
closing it is an exit path that skips the close, and the must-consume check rejects it.
Either close before any `?`, or defer the closes immediately.

## Owned handles and clones

`owned.clone()` makes another ownership reference to the same node. The count is
atomic, each clone is must-consume and closed exactly once, and closing one clone
leaves the others fully usable, including deriving views. Only the final owned close
initiates cancellation. Explicit early cancellation is the source's job, not an owned
close: `src.cancel()` and `src.close()` cancel immediately even while clones are live.
The source has no `clone()`; there is one cancelling authority.

```va
const fmt = @import("fmt")
const backdrop = @import("backdrop")
const mem = @import("mem")

fn main(): void | error {
    var storage: [512]u8
    var fixed = mem.heap.fixed(storage[0..512])
    defer unsafe { fixed.deinit() }
    const pair = backdrop.with_cancel(fixed.allocator())?
    const owned = pair.0
    const src = pair.1
    const clone = owned.clone()
    const bd = clone.backdrop()
    owned.close()
    const clone_live = !bd.is_done()
    clone.close()
    const final_cancels = bd.is_done()
    src.close()
    fmt.println("clone live {} final cancels {}", [clone_live, final_cancels])?
    return
}
```

Output:

```text
clone live true final cancels true
```

Closing the clone first and the original last behaves the same way: the original stays
usable after the clone closes, and its close is the one that cancels.

Logical closure is not memory reclamation. `close()` releases one ownership
reference; the final close cancels and wakes watchers, and the operating system wake
resource is released once the watchers drain. The node storage itself is quarantined:
`close()` never frees it, and it is reclaimed only when the allocator that provided it
is torn down. One retained node per `with_cancel(alloc)` call is the documented cost,
and it is why a view copy used after the final close observes Canceled instead of
dangling. The allocator obligations follow from that: the allocator must outlive every
owned handle, cancel source, derived view, and watcher for the node, and unsafe
allocator teardown (deinit, reset, or free) must not run while any of them is live.
Moving a handle somewhere else does not extend the allocator's lifetime. This does not
change VA's safety status: the no-UB promise for safe code is not met yet, and unsafe
teardown that breaks the obligation above is undefined behavior at the unsafe site.

Because both handles are synchronized types, cancelling from another thread is safe
code. Move the source into the child, or clone the owned handle into it, and keep the
view in the thread that blocks:

```va
const fmt = @import("fmt")
const backdrop = @import("backdrop")
const mem = @import("mem")
const thread = @import("thread")
const time = @import("time")

fn main(): void | error {
    var alloc = mem.heap.page()
    const pair = backdrop.with_cancel(alloc)?
    const owned = pair.0
    const src = pair.1
    const bd = owned.backdrop()
    const h = thread.spawn(fn(): void {
        _ = thread.sleep(backdrop.root(), time.Duration.from_millis(50))
        src.cancel()
        src.close()
        return
    })
    const slept = thread.sleep(bd, time.Duration.from_seconds(5))
    const cancelled = @is_error(slept) && slept == backdrop.BackdropError.Canceled
    _ = h.join()
    owned.close()
    fmt.println("cancelled {}", [cancelled])?
    return
}
```

Output:

```text
cancelled true
```

Capturing `src` consumed it: using `src` again in the parent is the same
already-finished error as closing twice. Concurrent `cancel()` calls are idempotent,
concurrent closes of clones in any order are safe, and only the final owned close
cancels on its own. Registration against closure is ordered too: a watcher blocked
when the final close lands wakes with `Canceled`, and a blocking call started after
closure fails `Canceled` at once instead of waiting. Moving a handle to another
thread does not move the allocator obligation with it: the allocator must still
outlive every handle, view, and watcher in every thread, and unsafe teardown while
any is live is undefined behavior at the unsafe site. The no-UB promise for safe code
is not met yet.

## Checking for cancellation

Code that runs for a long time checks its backdrop as it goes. The polling form is
`bd.is_done()`, a plain boolean:

```va
const fmt = @import("fmt")
const backdrop = @import("backdrop")
const mem = @import("mem")

fn work(bd: backdrop.Backdrop): i32 {
    var total = 0
    var i = 0
    while i < 100 {
        if bd.is_done() {
            return total
        }
        total = total + 1
        i = i + 1
    }
    return total
}

fn main(): void | error {
    var storage: [512]u8
    var fixed = mem.heap.fixed(storage[0..512])
    defer unsafe { fixed.deinit() }
    const pair = backdrop.with_cancel(fixed.allocator())?
    const owned = pair.0
    const src = pair.1
    const done = work(owned.backdrop())
    src.close()
    owned.close()
    fmt.println("{}", [done])?
    return
}
```

Output:

```text
100
```

`work` takes the backdrop as its first parameter, the convention for anything that can
block or run long. It checks once per iteration and returns early with whatever it has
if cancellation arrives. Checking is cooperative: nothing preempts a thread that never
looks. Check at loop heads and before blocking calls, at a granularity that matches how
quickly you need to stop.

There is also `bd.check()`, which returns `void | backdrop.BackdropError`: success if
not cancelled, the error if cancelled. It pairs with `@is_error` today:

```va
const fmt = @import("fmt")
const backdrop = @import("backdrop")
const mem = @import("mem")

fn main(): void | error {
    var storage: [512]u8
    var fixed = mem.heap.fixed(storage[0..512])
    defer unsafe { fixed.deinit() }
    const pair = backdrop.with_cancel(fixed.allocator())?
    const owned = pair.0
    const src = pair.1
    const bd = owned.backdrop()
    src.cancel()
    const r = bd.check()
    src.close()
    owned.close()
    if @is_error(r) {
        fmt.println("cancelled")?
        return
    }
    fmt.println("not cancelled")?
    return
}
```

Output:

```text
cancelled
```

`bd.check()?` also propagates with postfix `?` in a function whose
error union includes `backdrop.BackdropError`, which is the form the
standard library uses internally.

A backdrop can also carry a timeout. `bd.with_timeout(n)` derives a backdrop that becomes done on its own; the argument is an `i64` count of nanoseconds, and `backdrop.root().with_timeout(0)` is already done, so its `is_done()` is true immediately.

`bd.with_deadline(n)` exists with the same `i64` shape, taking an
absolute deadline on the monotonic clock, the same clock
`time.now_monotonic()` reads, rather than a duration.

## What cancellation wakes

On Linux, cancellation and deadlines wake the blocking operations
that wait in the standard library: pipe, socket, and terminal reads
and writes through `io` and `fs`, `thread.sleep`, and
`process.wait`. The wait never changes an inherited descriptor's
flags, so other processes sharing standard input or output observe
no change. Partial progress returns its count, and the next call
reports the backdrop error. Explicit cancel wins a tie with a
deadline. A regular file moves in chunks and one in-flight chunk
cannot be cancelled. Cancelling `process.wait` stops waiting; it
never kills the child, and the wait outcome hands the child handle
back so it stays waitable.

One limit to know. Joining a thread is not cancellable yet:
`h.join()` consumes the handle, and handing the handle back on
cancel needs an ownership shape the language does not have yet, so
there is no `join(bd)` form. On macOS, Windows, and WASI these
signatures check, but wake behaviour is unverified: the macOS
kqueue terminal path is designed but not implemented, and the
other hosted targets use precheck-plus-blocking fallbacks rather
than the Linux readiness wait. Do not rely on prompt cancellation
wakeups there yet.

## Status: what is not here yet

Honest status, so you do not go looking for pieces that do not exist:

- The blocking `sync` primitives exist on Linux x86_64 and
  aarch64, where waiters park on futexes. On other targets there
  is no thread runtime to spawn into, and the parking primitive
  itself is a no-op stub, so a wait there polls in bounded slices
  instead of parking; that path is unverified. Cancellation wakes
  a parked waiter within a bounded timeout slice rather than
  instantly.
- `sync` handles cross into `thread.scope` children only in this
  version. Unscoped capture is rejected, with a diagnostic that
  names a private implementation type; that wording is a bug.
- There is no async runtime, no task pool, and no netpoller. Threads
  are OS threads. Lightweight tasks, if they come, will live inside
  an explicitly created executor with an explicit allocator, never a
  hidden global scheduler. There is deliberately no thread pool
  either: size your own scoped workers with `thread.worker_count()`
  (the number of CPUs this process may run on, from
  `os.cpu_count()`), spawning that many children inside
  `thread.scope` and letting the scope join them. You own the
  workers, their storage, and their lifetime.
- Join cancellation is not here yet, for the ownership reason
  above. `#[synchronized]` is standard-library-only in this
  version: user types cannot claim internally synchronized
  transfer yet, and opening the attribute needs its own design
  ruling. The no-UB promise for safe code is not met yet.


## Common mistakes

- Dropping a join handle, or discarding it with `_ =`. Join it or
  detach it; the compiler insists, on every exit path.
- Detaching by default. Detach only when you truly do not care about
  the result or the panic.
- Capturing a view, slice, pointer, or `var` in a closure handed
  to unscoped `thread.spawn`. Move a synchronized handle or plain
  data instead, or use `thread.scope` for borrowing. Capturing a
  `backdrop.Backdrop` view unscoped is rejected; capture a clone
  of the owned handle and derive the view inside the child.
- Using a cancel source after capturing it into a child. Capture
  consumes it. Clone the owned handle first if both sides need
  one, and remember the source itself has no clone.
- Forgetting `src.close()` after `src.cancel()`, or forgetting
  `owned.close()` altogether. Cancel fires the signal; the closes
  finish the handles. A `?` between creation and a close breaks the
  must-consume check unless the closes are deferred.
- Expecting an owned `close()` to cancel while clones are live, or
  to free the node. Only the final close cancels, explicit early
  cancellation is `src.cancel()` or `src.close()`, and node storage
  is retained until the allocator is torn down.
- Tearing the allocator down while a handle, view, or watcher for
  its node is still live. The allocator must outlive all of them.
- Never checking the backdrop in a long loop. Cancellation is
  cooperative. A thread that never looks never stops.
- Passing the backdrop as a later parameter, or not at all. First
  parameter, by convention, in every function that can block.
- Capturing an atomic value itself in a scope child. That copies
  it into a separate object. Capture `&counter` so every child
  shares one address.
- Storing an ordering in a variable and passing that. Write the
  variant at the call site so the compiler can validate it.

## Summary

- `thread.spawn(f)` starts `f` on a new OS thread and returns a
  `thread.JoinHandle(T)`. Threads are 1:1 with OS threads; there is
  no hidden pool and no async coloring.
- `h.join()` returns `T | thread.PanicError`. A child panic becomes
  the error case; the parent keeps running.
- Handles, owned backdrops, and cancel sources are must-consume:
  finish each exactly once, with `join()` or `detach()` for handles
  and `close()` for owned backdrops and sources. Using one twice
  is an error.
- Values are copied or moved across threads. Unscoped captures
  must move by copy: scalars and synchronized handles cross,
  views, slices, and pointers do not. Capture consumes
  must-consume handles, including files, streams, and child
  processes passed or captured into a spawn. If starting the
  child fails, generated cleanup finishes them exactly once in
  the parent and `join()` reports a panic-tagged failure. A file,
  stream, or child still cannot be returned from a child, queued
  in a channel, or shared across parallel workers.
- `thread.scope { ... }` joins its children before the block exits,
  which makes borrowing `const` pointer-free values and static `str`
  safe inside the scope.
- `backdrop.root()` is never cancelled.
  `backdrop.with_cancel(alloc)` returns an owned backdrop and a
  cancel source, or `mem.AllocError`; derive views with
  `owned.backdrop()`, clone the owned handle for another reference,
  and remember only the final owned close cancels while the node
  storage stays retained until the allocator is torn down, and
  the allocator must outlive every handle, view, and watcher in
  every thread. Both handles are `#[synchronized]` standard
  library types and move across threads and channels in safe
  code; the view does not. Cancel propagates to children. Poll
  `bd.is_done()`, or test `bd.check()` with `@is_error`. Blocking
  functions take the backdrop first. The no-UB promise for safe
  code is not met yet.
- Atomics, `parallel_chunks`, and the blocking `sync` primitives
  (mutex, rwlock, frozen, channels, once, semaphore, wait group,
  condvar) exist. Handles are must-consume and `share()` is the
  only way to get another one.

## Exercises

1. Spawn two children that compute different values, join both inside
   a `thread.scope`, and print the sum. Then make one of them panic
   and handle the error case.
2. Write a `work` function that takes a backdrop first and counts
   until cancelled. Cancel it from `main` and print how far it got.
   You will need the cancel to happen while it runs; think about
   which thread does what.
3. Derive a child backdrop, cancel the parent, and confirm the child
   sees it. Then cancel only a child and confirm the parent does not.
4. Try to drop a join handle, discard one with `_ =`, and join one
   twice. Then forget an `OwnedBackdrop` close. Read the diagnostics.
