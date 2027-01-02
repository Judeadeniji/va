# The standard library

The standard library is ordinary VA source, shipped with the compiler and
imported by short package names: `@import("mem")`, `@import("collections")`,
and so on. There is no `std.` prefix and no prelude. If a program uses a
package, the import line at the top says so, which is the same honesty rule
the rest of the language follows: dependencies are visible in the source.

Fourteen packages exist today, each one a real package with its own
`va.toml` manifest and `lib.va` entry beside it, implementation
modules in `src/`, importing its siblings as
path dependencies (Chapter 10). Ten can be imported in a
freestanding build: `mem`, `collections`, `sync`, `backdrop`,
`io`, `fmt`, `math`, `time`, `string`, and `testing`. Some operations
inside those ten are still hosted, such as the page allocator, the
clocks, and parking a thread on a lock. Four packages are hosted only
and are rejected in a freestanding build: `fs`, `os`, `process`, and
`thread`. None of them links against libc or libm by default,
none of them allocates behind your back, and most of them work over
memory you provide. That last point shapes every API
in this chapter. A container either writes into a caller-provided buffer or
grows through an explicit allocator you pass in. A formatter writes into
your buffer or your writer. When something can fail, the failure is an
error value in the signature.

| Package | What it provides |
| --- | --- |
| `mem` | The `Allocator` interface, allocation helpers, slice copy/fill/compare, and the `mem.heap` allocators: fixed, growing arena, page, GPA, debug |
| `testing` | Failing allocator for out-of-memory tests, with allocation counters |
| `collections` | `List(T)` and `Map(K, V)` type functions, plus `String` and the `Bytes` alias |
| `io` | `Reader` and `Writer` interfaces, in-memory adapters, stream helpers |
| `fmt` | The print family, plus formatting into buffers and writers |
| `math` | Integer and float helpers with no libm dependency |
| `time` | Duration and calendar arithmetic, plus monotonic and wall clock reads |
| `string` | UTF-8 validation, decoding, and text helpers |
| `fs` | Hosted files: open, read, write, seek, rename, remove, directories, whole-file helpers |
| `os` | Arguments, environment, working directory, `cpu_count()`, `pid()`, `errno()`, exit |
| `process` | Spawn child processes, wait, signal |
| `thread` | Thread surface: `sleep`, `yield_now`, `worker_count()`, `current_id()`, `parallel_chunks`, plus the `spawn` and `scope` compiler forms |
| `sync` | Atomics, `fence`, Mutex, RwLock, Frozen, channels including BytesChannel, Once, OnceValue, Semaphore, WaitGroup, Condvar |
| `backdrop` | Cancellation and deadlines: the `Backdrop` view, `OwnedBackdrop`, and `CancelSource` |

`thread.spawn` and `thread.scope` remain compiler forms, covered in
[Concurrency](12-concurrency.md), and that chapter is also where
`sync`, `thread`, and `backdrop` get their full treatment. This
chapter tours the other packages in depth and summarizes those three
near the end, so the table above is the complete list either way.
Packages that do not exist yet are listed at the end of this chapter,
so you do not go looking for them.

## Allocators: `mem` and `mem.heap`

Chapter 8 introduced the allocator idea: a function that allocates takes a
`mem.Allocator` parameter, so allocation is visible in the signature and
the caller chooses where the memory comes from. Now the concrete pieces
exist. `mem.Allocator` is an interface value in the style of chapter 6: a
context pointer plus four function fields, `alloc`, `resize`, `remap`,
and `free`, all private: an allocator cannot be forged with a struct
literal, and raw construction and dispatch (`mem.allocator_from_raw`,
`mem.allocator_raw_alloc` and siblings) require `unsafe`, because the
raw vtable hands out uninitialized memory. Safe code uses the `mem`
helpers,
which initialize: `mem.alloc_bytes` zeroes what it returns, and the typed
helpers (`alloc_slice`, `create`, `dupe`, `grow_slice`, `resize_slice`,
`remap_slice`, `free_slice`, `destroy`) manage element types for you.

The `mem.heap` namespace provides five allocators, reached through the one `mem` import: there is no separate `heap` package to import, and no flat `mem.gpa()` spelling. There is still no global
heap to fall back on: each one is a value you create and keep alive.

- `mem.heap.fixed(buf)` returns a `Fixed` owner that bumps through a
  caller-provided byte buffer. Individual frees do nothing; `reset()`
  rewinds the whole buffer at once, invalidating everything allocated from
  it, and `deinit()` finishes the owner without freeing the buffer.
  `used()` and `remaining()` report the split. You keep a mutable
  alias of `buf`: it must outlive the owner, its views, and its
  allocations, and writing through your alias while allocations are
  live writes into those allocations. After deinit the buffer may
  be reused.
- `mem.heap.arena(backing, capacity)` bumps through chunks from another
  allocator, growing by adding chunks (doubling up to 1 MiB) when one
  fills, so `capacity` is a starting size, not a limit.
  `reset()` rewinds and keeps the chunks for reuse and
  `reset_free()` releases all but the first chunk; both borrow.
  `deinit()` consumes the owner and returns every chunk to the
  backing allocator.
  `reserved()` reports bytes held.
- `mem.heap.page()` asks the operating system for whole pages, one mapping
  per allocation, rounded up to a page multiple. It is stateless and
  thread-safe, and alignment above the page size works: the mapping base
  is stored in a header before the block, never recomputed from the
  length and alignment you pass back. `mem.heap.page_size()` reports the OS
  page size. Hosted only; a freestanding build rejects it.
- `mem.heap.gpa()` is the general-purpose allocator: size-class free lists
  from 16 bytes to 32 KiB carved out of page chunks, with larger or
  over-aligned requests going straight to the page allocator. It is
  locked and thread-safe, so one GPA can serve every thread in a
  program. `stats()` reports live bytes, live allocations, and pages
  held; `deinit()` consumes the owner, returns its chunks, and
  reports how many allocations were still live. A `Gpa` owner is
  move-only like the other owners: transferring it moves the
  deinit obligation, and sharing goes through
  `gpa.thread_safe_allocator()` views, which share one lock and
  one set of free lists while one thread keeps the owner.
  Allocating through a view after deinit reports out-of-memory
  instead of handing out stale slots. The zero `Gpa` value is not
  an owner and panics with a message pointing at `mem.heap.gpa()`.
- `mem.heap.debug(backing)` wraps another allocator and checks the contract
  on the way back in: double free, foreign free, length or alignment
  mismatch, resize or remap of a freed block, and canary corruption are
  counted and named by `violations()` and
  `last_violation()`, leaks are reported by the consuming
  `deinit()`, and
  poison fills make stale reads visible. It detects mistakes during
  development; it does not prevent them, and a clean run is not proof.

Owners move and views borrow (chapter 8 has the full rule): every
owner above, plus `testing.FailingAllocator`, is move-only and must
be finished with `unsafe { owner.deinit() }` exactly once or
transferred to a caller who finishes it. Ask each one for its
interface value with a method call: `fixed.allocator()`,
`arena.allocator()`, `gpa.allocator()`, `debug.allocator()`;
`mem.heap.page()` already returns one. The interface value borrows the
owner, so the owner binding must stay alive, at the same address,
and not reset or deinited while the view, a container holding it,
or an allocation made through it may still be used. An `Allocator`
is passed by value: copying it copies the interface, not the
storage, so every copy still depends on the same owner staying
alive. Taking a view pins `Fixed`, `Arena`, `DebugAllocator`, and
`FailingAllocator` to their binding; move those owners before
taking a view, or finish them where they stand. Where thread safety has to be part of the type, there is
`mem.ThreadSafeAllocator`, with private fields so safe code cannot
forge one from a single-threaded allocator. `mem.heap.page_thread_safe()`
returns one directly, and `gpa.thread_safe_allocator()` derives one
from a GPA. The `sync` primitives require this type, because their
storage may be freed by whichever thread finishes the last share.
Downgrading is always allowed: `ts.allocator()` gives back the plain
`mem.Allocator` view. In practice that means
declaring the storage first, then the allocator, then the things that
allocate, and tearing down in reverse order. `fixed` and `arena` are
single-threaded; `page` and `gpa` may be shared across threads; `debug`
locks its bookkeeping and inherits its backing allocator's limits.

For out-of-memory testing, `testing.failing(backing, n)` wraps an
allocator and fails allocation `n` and every later one (a remap that has
to move counts; in-place resize allocates nothing and is never failed).
Its `deinit()` consumes the owner, frees nothing, and invalidates
its views.
Run the code under test with `n = 0, 1, 2, ...` until it succeeds, with
`mem.heap.debug` underneath, and every failure path has to clean up after
itself. That is the rest of the `testing` package for now; the wider
framework is designed but not built.

Allocation failure is `mem.AllocError`, an error set with two variants:
`OutOfMemory` when the backing storage cannot satisfy the request, and
`InvalidAlignment` when the alignment is not a power of two. It is never a
null pointer and never a panic. This complete program allocates through a
fixed buffer, checks both failure modes, and uses the `mem` slice helpers:

```va
const fmt = @import("fmt")
const mem = @import("mem")

fn main(): void | error {
    var storage: [256]u8
    var fixed = mem.heap.fixed(storage[0..256])
    defer unsafe { fixed.deinit() }
    var alloc = fixed.allocator()

    var buf = mem.alloc_bytes(alloc, 16, 8)?
    unsafe { buf[0] = 42 }
    fmt.println("byte {} used {}", [unsafe { buf[0] }, fixed.used()])?
    unsafe { mem.free_bytes(alloc, buf, 16, 8) }

    const too_big = mem.alloc_bytes(alloc, 10000, 8)
    const bad_align = mem.alloc_bytes(alloc, 4, 3)
    fmt.println("oom {} badalign {}", [@is_error(too_big), @is_error(bad_align)])?

    var dst: [4]i32
    var src: [4]i32 = [40, 2, 0, 0]
    mem.copy(i32, dst[0..4], src[0..4])
    mem.set(i32, dst[2..4], 7)
    fmt.println("copy {} {} eql {}", [dst[0] + dst[1], dst[3], mem.eql(i32, src[0..2], dst[0..2])])?
    fmt.println("align {} pow2 {}", [mem.align_up(13, 8), mem.is_power_of_two(8)])?

    {
        var arena = mem.heap.arena(alloc, 128)?
        defer unsafe { arena.deinit() }
        var aalloc = arena.allocator()
        const block = mem.alloc_bytes(aalloc, 32, 8)?
        _ = block
        unsafe { arena.reset() }
    }

    unsafe { fixed.reset() }
    fmt.println("used after reset {}", [fixed.used()])?
    return
}
```

```text
byte 42 used 16
oom true badalign true
copy 42 7 eql true
align 16 pow2 true
used after reset 0
```

Things to notice:

- `mem.alloc_bytes(alloc, len, align)` returns `[*]u8 | mem.AllocError`.
  The many-item pointer is the raw form; indexing it is an `unsafe`
  operation, as chapter 8 explained. Most code should not allocate raw
  bytes at all. It should let a collection allocate, which is the next
  section.
- Allocation is safe; invalidation is not. `mem.free_slice`,
  `mem.destroy`, `mem.free_str`, and the successful forms of
  `mem.resize_slice`, `mem.remap_slice`, and `mem.grow_slice` (with
  their `_init` variants) require `unsafe`, as do `reset()`,
  `reset_free()`, and `deinit()` on the heap owners and `deinit()`
  on `List`, `Map`, `Bytes`, and `String`. The compiler cannot
  track copies of a slice, so the `unsafe` block is your
  assertion: this is the unique owning use, through the matching
  allocator, and no alias taken beforehand is used afterwards. A
  wrong assertion is undefined behavior at the unsafe site.
  Closing a file, waiting on a child, and signalling a child are
  not in this list: `file.close()`, `process.wait(bd, child)`, and
  `child.kill(signal)` are safe code with no `unsafe` block. The
  descriptor and pid fields are private, so safe code cannot
  forge a handle, and the compiler enforces exactly one consuming
  close or wait, so there is no unverifiable contract left for an
  `unsafe` block to assert. Say it plainly: safe VA code can still double free
  and use freed memory, so VA does not yet promise that safe code
  alone cannot reach undefined behavior. `mem.free_bytes` takes the
  length and alignment back and requires `unsafe` for the same
  reason. Freeing needs no
  hidden bookkeeping in the allocation itself, but it does mean the caller
  must remember what it asked for. With a `Fixed` allocator the free is a
  no-op and `reset()` is the real reclamation; with other allocators the
  length and alignment must match the allocation.
- `mem.copy(T, dst, src)`, `mem.set(T, dst, value)`, and
  `mem.eql(T, a, b)` are generic slice helpers. Like all type functions
  (chapter 9), the element type is an explicit first argument:
  `mem.copy(i32, ...)`. `copy` requires equal lengths, is overlap-safe,
  returns nothing, and panics on unequal lengths in every optimize mode,
  including release-fast. Slice the longer side down first if you mean a
  partial copy. These helpers move memory a machine word at a time, so
  bulk copies and fills do not need a hand-written loop to be fast.
- `mem.align_up(value, align)` and `mem.is_power_of_two(n)` are the small
  arithmetic helpers allocator authors need. `align_up` requires a
  power-of-two alignment; when that is in doubt, `align_up_checked`
  returns an optional instead, null for a bad alignment or on
  overflow. `align_down` and `align_down_checked` are the downward
  pair.

A complete program over the page and GPA allocators, with the debug
wrapper catching a double free:

```va
const fmt = @import("fmt")
const mem = @import("mem")

fn main(): void | error {
    var pages = mem.heap.page()
    var dbg_leaks: usize = 0
    var gpa_leaks: usize = 0
    {
        var state = mem.heap.gpa()
        errdefer unsafe { _ = state.deinit() }
        var alloc = state.allocator()
        var dbg = mem.heap.debug(alloc)
        errdefer unsafe { _ = dbg.deinit() }
        var dalloc = dbg.allocator()
        var xs = mem.alloc_slice(i32, dalloc, 4)?
        xs[0] = 40
        xs[3] = 2
        fmt.println("sum {}", [xs[0] + xs[3]])?
        unsafe { mem.free_slice(i32, dalloc, xs) }
        unsafe { mem.free_slice(i32, dalloc, xs) }
        fmt.println("violations {}", [dbg.violations()])?
        dbg_leaks = unsafe { dbg.deinit() }
        gpa_leaks = unsafe { state.deinit() }
    }
    fmt.println("leaks {}", [dbg_leaks])?
    fmt.println("gpa leaks {}", [gpa_leaks])?
    var big = mem.alloc_bytes(pages, 100000, 16)?
    unsafe { big[99999] = 1 }
    unsafe { mem.free_bytes(pages, big, 100000, 16) }
    fmt.println("page size {}", [mem.heap.page_size()])?
    return
}
```

```text
sum 42
violations 1
leaks 0
gpa leaks 0
page size 4096
```

The page size line prints your operating system's page size. The double
free is counted and refused, so the GPA underneath is not corrupted by
the mistake being reported. That is the debug allocator's whole job:
detection during development, not prevention in production.

## Collections: owning and fixed-storage containers

Storage ownership is in the type. The owning containers,
`collections.List(T)`, `collections.Map(K, V)`,
`collections.String`, and `collections.Bytes`, grow through an
explicit allocator and owe `unsafe { xs.deinit() }` to return
their storage, however they were allocated. The fixed-storage
containers, `collections.FixedList(T)`,
`collections.FixedMap(K, V)`, `collections.FixedString`, and
`collections.FixedBytes`, write into a caller-provided buffer,
cannot grow past it, own no storage, and owe nothing: they are
copyable, copies alias the same buffer, and there is no
`deinit` to call. A fixed value is not the owning type and does
not convert implicitly; `to_owned(alloc)` copies it into the
owning container when it needs to grow or outlive the buffer.

`collections.List(T)` is a type function (chapter 9) that builds a
growable list type for element type `T`, and
`collections.FixedList(T)` is its fixed-storage counterpart:

- `collections.List(T).init(alloc)` starts empty and grows through an
  explicit `mem.Allocator`, doubling capacity as needed. Call
  `unsafe { xs.deinit() }` to return the storage.
- `collections.FixedList(T).on_buf(buf)` writes into a caller-provided slice.
  The list cannot grow past `buf.len`; a push that would overflow returns
  `mem.AllocError.OutOfMemory` and changes nothing. Caller-alias
  contract: you keep a mutable alias of `buf`, it must outlive the
  list and every view taken from it, and writing through your alias
  while elements are live writes into the list's elements. Treat
  the buffer as the list's storage until the list and its views are
  dead, after which it may be reused. `FixedBytes.on_buf` has the same
  contract.

Annotating the binding, as in
`var xs: collections.List(i32) = collections.List(i32).init(alloc)`, is
clear and always works, and the examples in this chapter write it that
way. It is not required for a direct `List(T)`, `FixedList(T)`,
`Map(K, V)`, or `FixedMap(K, V)` construction:
`var xs = collections.List(i32).init(alloc)` resolves
`xs.push(42)` from the receiver. The annotation is load-bearing
for a `to_owned(alloc)` result, as in
`var owned: collections.List(i32) = xs.to_owned(alloc)?`, and for
the `collections.Bytes` alias, covered below.

The methods are what you would expect, with VA's error and optional
discipline: `push(value)` and `append(values)` return
`void | mem.AllocError`; `get(index)` returns `?T`, null when out of
bounds, instead of panicking; `pop()` returns `?T`, null when empty;
`set(index, value)` returns whether the index was in bounds; `view()`
returns the live elements as a mutable `[]T` slice, so writing an
element through it updates the list while the list keeps that
storage; `clear()` drops the elements and keeps the storage;
`is_empty()`, `len()`, and `cap()` report the state. A `push` or
`append` that fits in the spare capacity takes an inline fast path
and makes no growth call; only a full list pays for growing (or,
on a buffer, for the `OutOfMemory` error). The fields are private: there is no public backing slice to
forge or to mistake for the element count, so `view()` is how you
reach the elements.

A must-consume element is admitted in an owning list, and
teardown finishes it recursively. `fs.File`, `process.Child`,
`backdrop.CancelSource`, a `sync` handle, a nested owning
container such as `collections.List(collections.List(i32))` or
`collections.List(collections.String)`, and your own
`#[must_consume]` type with a receiver-only finisher can all be
elements. `push` transfers the element in, but check the result:
on allocation failure the element is handed back to your binding
and is still yours to finish exactly once, and discarding the
result is a compile error. Bind the element first; a temporary
element has no binding to hand back to. `pop()` and
`remove_at(index)` transfer an element out, `set(index, value)`
finishes the replaced element exactly once (out of bounds, it
returns false and hands the new element back), `clear()` finishes
every element and keeps the storage, and `deinit()` finishes the
remaining elements in reverse order, then returns the storage.
`get`, `view`, and `append` copy elements out while the list
keeps them, so they are rejected with error E0517 for
must-consume elements. Borrow an element in place with
`at(index)`, which returns a pointer to the element place or
null when out of bounds: read and write fields through it, but
do not copy the element out or finish it, and the pointer dies
when the list grows, shrinks, or is deinited. `swap(a, b)`
exchanges two elements without finishing either, which is how
must-consume elements are reordered. The retained forms stay rejected
with E0517: `collections.List(?fs.File)`,
`collections.List(fs.File | error)`, a handle under a slice, and
an unannotated aggregate containing a handle, because teardown
cannot tell whether the handle is present or has no finisher to
call. An annotated aggregate is itself a must-consume element
and is admitted, as in a `Record` with a `collections.String`
field and a `deinit` that finishes it. Fixed storage stays
rejected: `collections.FixedList(fs.File)` has no teardown and
you keep a mutable alias of the buffer, so a handle could be
copied out, overwritten, or left unfinished when the buffer is
reused. Build an owning list with an allocator instead.

```va
const fmt = @import("fmt")
const mem = @import("mem")
const collections = @import("collections")

fn main(): void | error {
    var outer: collections.List(collections.List(i32)) = collections.List(collections.List(i32)).init(mem.heap.page())
    defer unsafe { outer.deinit() }
    var inner: collections.List(i32) = collections.List(i32).init(mem.heap.page())
    _ = inner.append([1, 2, 3])
    const pushed = outer.push(inner)
    if @is_error(pushed) {
        unsafe { inner.deinit() }
        return pushed.?
    }
    fmt.println("outer {}", [outer.len()])?
    return
}
```

```text
outer 1
```

```va
const fmt = @import("fmt")
const mem = @import("mem")
const collections = @import("collections")

fn main(): void | error {
    var storage: [8192]u8
    var fixed = mem.heap.fixed(storage[0..8192])
    defer unsafe { fixed.deinit() }
    var alloc = fixed.allocator()

    var xs: collections.List(i32) = collections.List(i32).init(alloc)
    defer unsafe { xs.deinit() }
    var i: i32 = 0
    while i < 20 {
        xs.push(i)?
        i = i + 1
    }
    xs.append([100, 200])?
    fmt.println("len {} cap {} last {} empty {}", [xs.len(), xs.cap(), xs.get(21).?, xs.is_empty()])?
    fmt.println("pop {} set {} get {}", [xs.pop().?, xs.set(0, 42), xs.get(0).?])?
    fmt.println("view {} oob {}", [xs.view().len, xs.get(999) == null])?
    xs.clear()
    fmt.println("cleared {} cap {}", [xs.len(), xs.cap()])?

    var buf: [2]i32
    var ys: collections.FixedList(i32) = collections.FixedList(i32).on_buf(buf[0..2])
    ys.push(40)?
    ys.push(2)?
    fmt.println("buf full push error {}", [@is_error(ys.push(3))])?
    fmt.println("buf sum {}", [ys.get(0).? + ys.get(1).?])?
    var owned: collections.List(i32) = ys.to_owned(alloc)?
    defer unsafe { owned.deinit() }
    owned.push(3)?
    fmt.println("owned len {} sum {}", [owned.len(), owned.get(0).? + owned.get(1).? + owned.get(2).?])?
    return
}
```

```text
len 22 cap 32 last 200 empty false
pop 200 set true get 42
view 21 oob true
cleared 0 cap 32
buf full push error true
buf sum 42
owned len 3 sum 45
```

Cleanup is explicit, checked, and only the owning types owe it.
`List(T)`, `Map(K, V)`, `String`, and `Bytes` (an alias for
`List(u8)`, so it inherits the obligation) are must-consume types
(chapter 8) finished by `deinit()`: however the container was
allocated, exactly one `unsafe { xs.deinit() }` must run on every
exit path, or the container must be transferred to a new owner by
returning it or passing it by value. Copying an owning container
is a move, so the copy is the owner and finishing both bindings
is a compile error (E0502), and forgetting one is a compile error
naming `deinit` (E0501), including on a `?` error exit before a
`deinit()` written at the end of the function. That is why the
examples register `defer unsafe { xs.deinit() }` right after
construction. A fixed list has no `deinit` and no obligation: the
caller still owns the buffer, copies are free, and once every
fixed list and view over it is dead the buffer may be reused.
There are no destructors; the check is what stands between an
owning container and a leak, and it does not make safe code
unable to double free or use freed memory through a view taken
before `deinit()`.

Passing an owning container by value transfers it: the caller
loses it and the callee must finish or return it. Parameters are
const bindings and `deinit` takes `*List(T)`, so a callee that
takes ownership binds a mutable local first, `var local = xs`,
then calls `unsafe { local.deinit() }` (or registers the deferred
form). A helper that only reads a container should not take it by
value at all: take `*collections.List(T)` when it needs the
container methods, or a slice view, `xs.view()` passed as
`[]const T`, when it only needs the elements. The container's own
methods (`len()`, `get()`, `view()`, and the rest) borrow, so
calling them never transfers anything.

Growth is the safe side of that split. A view aliases the
container storage while the container keeps it, so writes the
container makes before growth are visible through the view: a
read-only view is not a snapshot and not a freeze. When a `List`,
`Map`, `Bytes`, or `String` grows, the old buffer is not freed: it
is quarantined, retained until `deinit()`, so a `view()`,
`as_str()`, or `entries()` taken before growth stays valid memory
instead of dangling, holding the contents it had when the storage
was replaced. Later container writes go to the new storage and do
not update the stale view, and writing through a stale mutable
view does not update the container. Read-only is not a lifetime
either: `deinit()` frees current and quarantined storage, which
is why it needs the unsafe assertion that no view taken beforehand
is used afterwards. The cost is retained memory: with
doubling growth the quarantined buffers add up to about one extra
current capacity, so a list of 100,000 `i64` values holds
1,048,576 bytes of current capacity and 2,097,504 bytes retained
in total, and a 100,000-byte string holds 131,072 bytes of
capacity and 262,512 bytes retained. `retained_bytes()` on each
container reports current plus quarantined storage, records
included, so the cost is visible rather than hidden. `deinit()`
is the point where current and quarantined storage finally go
back, which is why it needs the unsafe assertion.
An arena-backed container owes the same `deinit()` as a
general-purpose-allocator one: the obligation is on the type, not
on the allocator. The per-request arena pattern from chapter 8 is
therefore deinit-then-reset: finish each container (a deferred
`deinit()` does this at scope exit), then reset the arena to
reclaim everything else allocated from it at once. Deiniting an
arena-backed container returns its storage to the arena, which is
harmless, and resetting first and deiniting after would free into
reclaimed memory.
A generic must-consume wrapper holding a container is the same
story one level up: its finisher drops the wrapped container at
the concrete specialization, exactly once, before any arena reset
reclaims the storage underneath it (chapter 8).

Two specializations cover the common byte and text cases.
`collections.Bytes` is an alias for `List(u8)`, created with
`collections.Bytes.init(alloc)`, and `collections.FixedBytes` is
an alias for `FixedList(u8)`, created with
`collections.FixedBytes.on_buf(buf)`. The binding needs no
annotation: `var bytes = collections.Bytes.init(alloc)` infers
`collections.List(u8)`, and method calls such as
`bytes.push(...)` resolve from the receiver, the same as a
binding inferred from any function returning a generic
instantiation, such as `fs.read_file(...)`.
`collections.String` is a growable UTF-8 string built on a byte
list, created with `collections.String.init(alloc)`;
`collections.FixedString` is the fixed-storage form, created
with `collections.FixedString.on_buf(buf)` inside an `unsafe`
block (you assert the buffer is not written through another
alias while the string or a `str` view of it is live, and that
it outlives them). Both have `push_str(s)` to append text,
`as_str()` to view the contents as a `str`, `as_bytes()` to view
the live bytes, and `len()` and `cap()` for the byte length and
capacity; only the owning `String` has `deinit()`. Text appended with `push_str` is already valid
UTF-8 because it starts as `str`, so `as_str()` needs no validation pass.

```va
const fmt = @import("fmt")
const mem = @import("mem")
const collections = @import("collections")

fn main(): void | error {
    var sbuf: [32]u8
    var s = unsafe { collections.FixedString.on_buf(sbuf[0..32]) }
    s.push_str("hello ")?
    s.push_str("va")?
    fmt.println("string {} len {}", [s.as_str(), s.len()])?

    var storage: [1024]u8
    var fixed = mem.heap.fixed(storage[0..1024])
    defer unsafe { fixed.deinit() }
    var alloc = fixed.allocator()
    var owned = collections.String.init(alloc)
    defer unsafe { owned.deinit() }
    owned.push_str("owned")?
    fmt.println("owned {}", [owned.as_str()])?

    var bytes = collections.Bytes.init(alloc)
    defer unsafe { bytes.deinit() }
    bytes.push(u8(65))?
    fmt.println("bytes {} {}", [bytes.len(), bytes.get(0).?])?
    return
}
```

```text
string hello va len 8
owned owned
bytes 1 65
```

## Collections: `Map(K, V)` and `FixedMap(K, V)`

`collections.Map(K, V)` is an open-addressing hash map that owns
its storage, and `collections.FixedMap(K, V)` is the
fixed-storage form over a caller-provided entry buffer. Both
follow the same explicitness rule as everything else: there is
no default hash for an arbitrary key type, so hash and equality
functions are part of the map's construction. For the common
cases there are ready-made constructors:

- `collections.FixedMap(str, V).str_on_buf(entries)` for `str` keys over a
  caller-provided entry buffer (caller-alias contract below), and
  `collections.Map(str, V).str_init(alloc)` for a growing one.
- `collections.FixedMap(i64, V).int_on_buf(entries)` for `i64` keys over a
  caller-provided entry buffer (caller-alias contract below), and
  `collections.Map(i64, V).int_init(alloc)` for a growing one.
  These built-in constructors tag the map so probing hashes and
  compares keys directly; a custom hash and equality pair is
  stored as function values and called indirectly.
- `collections.FixedMap(K, V).on_buf(entries, hash, eq)` and
  `collections.Map(K, V).init(alloc, hash, eq)` for any key type, over a
  buffer or growing through an allocator.

The entry buffer is an array of `collections.Entry(K, V)`, zeroed, with a
length that should be a power of two for even probing. Every
`on_buf` form has the caller-alias contract: you keep a mutable
alias of the entry buffer, it must outlive the map and every view
taken from it, and writing through your alias while entries are
live writes into the map's slots and can corrupt its probing
invariants. Treat the buffer as the map's storage until the map
and its views are dead, after which it may be reused, re-zeroed
first. `collections.FixedString.on_buf` is stricter and requires
`unsafe`, because a caller alias could write invalid UTF-8
behind a live `str` view. Annotating the binding is optional for
a direct `Map(K, V)` or `FixedMap(K, V)` construction, as with
lists. `put(key, value)` inserts or replaces and returns
`void | mem.AllocError`; `get(key)` returns `?V`, null when absent;
`contains(key)` and `remove(key)` report presence; `len()`, `cap()`,
and `is_empty()` report the state, and `entries()` exposes the entry
storage for iteration as a read-only `[]const Entry(K, V)` view.
Only the owning map has `deinit()`, returning its storage to the
allocator; a fixed map converts with `to_owned(alloc)`. The map
fields are private. The view length is the capacity, not the live count,
so unused and deleted slots are in it: a live entry has `used` true
and `deleted` false, and iteration skips the rest. The view cannot
be written through, neither a whole slot nor a field of one, so
`used`, `deleted`, a key, and a value cannot be forged behind the
map: change the map with `put` and `remove`. This differs from
`List.view()`, which stays a mutable `[]T` because list elements
are the caller's own data, with no container invariant to forge.
For a fixed map the view aliases the caller's buffer, so the
caller must keep that buffer alive and must not write it behind
the map. A fixed map that fills up returns `OutOfMemory` from
`put` for a new key rather than growing, so size the buffer for
the job: the map grows or fails when the load would pass about
seventy percent. Replacing an existing key always succeeds.

A must-consume value is admitted in an owning map, so
`collections.Map(i64, fs.File)` and
`collections.Map(i64, collections.List(i32))` work, and every
map method resolves for handle values. `put` transfers the value
in and finishes any previous value for the key exactly once;
check the result, because on allocation failure the value is
handed back to your binding. `take(key)` transfers the value
out, `remove(key)` finishes it exactly once, `clear()` finishes
every live value and keeps the storage, and `deinit()` finishes
every remaining value, then returns the storage. `get` and
`entries` copy values out while the map keeps them, so they are
rejected with error E0517 for must-consume values. Borrow a
value in place with `at(key)`, which returns a pointer to the
value place or null when absent, under the same rules as
`List.at`. A
must-consume key stays rejected with E0517, because hashing and
equality copy the key on every probe, and fixed storage stays
rejected for values as it does for lists:
`collections.FixedMap(i64, fs.File)` has no teardown to finish
the values. The retained optional, error-union, slice, and
unannotated aggregate forms are rejected for values exactly as
for list elements.

```va
const fmt = @import("fmt")
const collections = @import("collections")

fn main(): void | error {
    var entries: [16]collections.Entry(str, i32)
    var m: collections.FixedMap(str, i32) = collections.FixedMap(str, i32).str_on_buf(entries[0..16])
    m.put("answer", 42)?
    m.put("answer", 43)?
    m.put("other", 1)?
    fmt.println("get {} len {} contains {} missing {}", [m.get("answer").?, m.len(), m.contains("other"), m.get("nope") == null])?
    fmt.println("remove {} contains {}", [m.remove("other"), m.contains("other")])?
    const view: []const collections.Entry(str, i32) = m.entries()
    var live: usize = 0
    var i: usize = 0
    while i < view.len {
        if view[i].used && !view[i].deleted { live = live + 1 }
        i = i + 1
    }
    fmt.println("entries len {} live {}", [view.len, live])?
    return
}
```

```text
get 43 len 2 contains true missing true
remove true contains false
entries len 16 live 1
```

Note the second `put` for `"answer"` replaced the value without growing
the length, and `get` of an absent key is null, which is why the
`missing` comparison prints `true`.

For other key types, supply the hash and equality as closure values. This
complete program grows an `i64`-keyed map through an allocator:

```va
const fmt = @import("fmt")
const mem = @import("mem")
const collections = @import("collections")

fn main(): void | error {
    var storage: [16384]u8
    var fixed = mem.heap.fixed(storage[0..16384])
    defer unsafe { fixed.deinit() }
    var alloc = fixed.allocator()
    const hash = fn(k: i64): u64 { return u64(k) *% 11400714819323198485 }
    const eq = fn(a: i64, b: i64): bool { return a == b }
    var g: collections.Map(i64, i32) = collections.Map(i64, i32).init(alloc, hash, eq)
    defer unsafe { g.deinit() }
    var i: i64 = 0
    while i < 100 {
        g.put(i, i32(i * 2))?
        i = i + 1
    }
    fmt.println("grown len {} cap {} get {}", [g.len(), g.cap(), g.get(21).?])?
    return
}
```

```text
grown len 100 cap 256 get 42
```

For `i64` keys over a buffer, `collections.FixedMap(i64, V).int_on_buf(entries)`
is the ready-made constructor, with the hash and equality supplied for
you, exactly as `str_on_buf` does for `str` keys, and `int_init(alloc)`
and `str_init(alloc)` on `Map` are the growing forms of the same idea.
Reach for the explicit `FixedMap(K, V).on_buf` and `Map(K, V).init`
forms when your key type is neither, or when you want a hash of
your own.

## Streams: `io` and `fmt`

`io.Reader` and `io.Writer` are interface values in the chapter 6 style: a
context pointer plus function pointers, with private fields so safe
code cannot forge one or call the raw vtable. A `Reader` has one
operation, `read(bd, buf)`, returning how many bytes arrived. A
`Writer` has `write(bd, data)` and `flush(bd)`. The backdrop leads,
as in every blocking signature, and the error union is canonical:
`io.IoError | backdrop.BackdropError`. Cancellation is never an
`IoError` variant; `BackdropError.Canceled` and
`BackdropError.DeadlineExceeded` say which signal fired, and explicit
cancel wins when both have fired. Custom streams build one with
`io.reader_from_raw(ctx, read)` or
`io.writer_from_raw(ctx, write, flush)` inside `unsafe`, asserting the
context matches its functions, exactly like
`mem.allocator_from_raw`; the raw functions take the backdrop first
too. The `io.IoError` variants are `WriteFailed`, `ReadFailed`,
`UnexpectedEof`, and `NoSpaceLeft`.

Partial progress is reported, not hidden: a read or write that moved
some bytes returns that count, and the next call reports the backdrop
error. On Linux, a pipe, socket, or terminal read or write waits for
readiness and the cancel signal together, so cancelling wakes it
promptly. It never changes the descriptor's flags: an inherited
standard stream keeps the exact file status flags other processes
sharing it observe. A regular file moves in chunks, and one chunk
already in flight cannot be cancelled; the backdrop is checked
between chunks. The in-memory adapters check the backdrop before
touching memory, so a fired backdrop fails even a sink write. There
is no buffered reader or writer yet: no `BufReader`, no `BufWriter`,
so there are no buffered bytes to reason about beyond the stdout
buffer below.

The adapters in the package work over caller-provided memory, with no
hidden buffering:

- `io.slice_reader(buf)` reads from a byte slice; `reader()` gives the
  `Reader` view and `remaining()` reports what is left.
- `io.fixed_writer(buf)` writes into a byte slice; `writer()` gives the
  `Writer` view, `written()` returns the bytes so far, and
  `reset()` empties it. Writing past the end fills what fits and
  returns that count; the next write returns `IoError.NoSpaceLeft`.
- `io.sink()` is a writer that discards everything. It still checks
  the backdrop first, so a fired backdrop fails even a sink write, as
  noted above. `io.empty()` is a reader already at end of input.
  `io.zero()` is a reader that fills every buffer with zero bytes,
  forever. Both readers check the backdrop the same way.

On top of those, `w.write_all(bd, data)` retries short writes until
all of `data` is out, `r.read_exact(bd, buf)` reads until the buffer
is full or returns `UnexpectedEof`, and
`dst.copy_from(bd, src, scratch)` copies a
stream through a scratch buffer you provide, returning the byte count.
The adapter state fields are private too; `remaining()`, `written()`,
and `reset()` are the way in.

The `fmt` package has two layers. The print family you have used since
chapter 1, `fmt.print`, `fmt.println`, `fmt.eprint`, and
`fmt.eprintln`, is provided by the compiler, which checks the format
string against the argument array at compile time. The print family
uses the root backdrop internally and is not cancellable: a cancelled
backdrop elsewhere in your program does not stop `fmt.println`. When
output must respect cancellation, use
`fmt.write(bd, writer, template, args)` or `fmt.writeln`, which take
the backdrop first and return
`void | io.IoError | backdrop.BackdropError`; a fired backdrop writes
nothing. Each
print call formats into a frame buffer first, so a `println` reaches
the stream as one piece, not one write per piece of the line.
Stdout is buffered: line-buffered when it is a terminal (a newline
pushes the line out), block-buffered otherwise (bytes go out in
8192-byte blocks). The buffer is flushed for you on normal exit, on
error return from `main`, and before a panic message prints, so
output is not lost on those paths. Call `io.flush_stdout(bd)`, or
`flush(bd)` on the `io.stdout()` writer, when bytes must be visible
now. A cancelled stdout flush keeps the unwritten suffix buffered for
a later flush, so bytes are neither lost nor duplicated. While a
cancellable stdout write or flush waits, it holds the stdout lock, so
a concurrent `fmt.println` can wait behind it.
Stderr is never buffered, and writing to stderr first flushes stdout, so the two streams stay in program order. One ordering warning: a raw fd write that
bypasses `fmt` and `io.stdout()` (for example a direct `os` syscall
to fd 1) can overtake bytes still sitting in the stdout buffer, so
flush first when ordering against raw writes matters. Each
`fmt.println` and `fmt.eprintln` call is also synchronized
as one unit, formatting and write together, so lines from concurrent
threads do not interleave; `fmt.print` and general writer output are
not synchronized for you. Under
it, the package source provides freestanding building blocks that allocate
nothing: `fmt.format_i64(buf, value)`, `format_u64`, `format_usize`,
`format_bool`, and `format_f64_fixed(buf, value, precision)` format one
value into your buffer and return the written `str`, or
`mem.AllocError.OutOfMemory` when the buffer is too small.
`fmt.write_str(bd, w, s)`, `write_bytes`, `write_i64`, `write_u64`,
and `write_bool` write one value to an `io.Writer`, backdrop first,
returning the same canonical error union. Fixed-point float formatting is for
display; it is not a shortest round-trip representation.

```va
const fmt = @import("fmt")
const mem = @import("mem")
const io = @import("io")
const backdrop = @import("backdrop")

fn main(): void | error {
    const bd = backdrop.root()
    var out_buf: [64]u8
    var fw = io.fixed_writer(out_buf[0..64])
    var w = fw.writer()
    fmt.write_str(bd, &w, "n=")?
    fmt.write_i64(bd, &w, 42)?
    fmt.write_str(bd, &w, " ")?
    fmt.write_bool(bd, &w, true)?
    fmt.println("writer [{}]", [unsafe { mem.str_from_bytes_unchecked(fw.written()) }])?

    var in_buf: [5]u8 = [104, 101, 108, 108, 111]
    var sr = io.slice_reader(in_buf[0..5])
    var r = sr.reader()
    var got: [5]u8
    r.read_exact(bd, got[0..5])?
    fmt.println("read {} remaining {}", [unsafe { mem.str_from_bytes_unchecked(got[0..5]) }, sr.remaining()])?

    var src_buf: [4]u8 = [1, 2, 3, 4]
    var sr2 = io.slice_reader(src_buf[0..4])
    var r2 = sr2.reader()
    var dst_buf: [8]u8
    var fw2 = io.fixed_writer(dst_buf[0..8])
    var w2 = fw2.writer()
    var scratch: [2]u8
    const copied = w2.copy_from(bd, &r2, scratch[0..2])?
    fmt.println("copied {} written {}", [copied, fw2.written().len])?

    var sink_w = io.sink()
    sink_w.write_all(bd, [1, 2, 3])?
    var empty_r = io.empty()
    var one: [1]u8
    fmt.println("eof error {}", [@is_error(empty_r.read_exact(bd, one[0..1]))])?

    var tiny: [2]u8
    var fw3 = io.fixed_writer(tiny[0..2])
    var w3 = fw3.writer()
    fmt.println("nospace {}", [@is_error(w3.write_all(bd, [1, 2, 3]))])?

    var buf1: [32]u8
    var buf2: [32]u8
    var buf3: [32]u8
    var buf4: [32]u8
    fmt.println("fmt {} {} {} {}", [fmt.format_i64(buf1[0..32], -42)?, fmt.format_u64(buf2[0..32], 123456789)?, fmt.format_bool(buf3[0..32], true)?, fmt.format_f64_fixed(buf4[0..32], 3.14159, 2)?])?
    return
}
```

```text
writer [n=42 true]
read hello remaining 0
copied 4 written 4
eof error true
nospace true
fmt -42 123456789 true 3.14
```

Each formatted value above gets its own buffer, because a formatted
`str` views the buffer it was written into. Formatting four values
into one shared buffer in a single argument list would leave all four
views looking at whichever bytes were written last.

`mem.str_from_bytes_unchecked(bytes)` views bytes as `str` without
checking UTF-8. It is the right tool for bytes your own code just wrote as
text, and the wrong tool for untrusted input; the `string` package below
has the checked conversion. Its sibling `mem.bytes_from_str(s)` views
text as bytes, aliasing the string.

The whole-template forms exist too. `fmt.buf_print(buf, template, ...)`
formats into your buffer and returns `str | mem.AllocError`, with
overflow as the error. `fmt.frame_print(template, ...)` formats into a
frame buffer and returns a `str` that cannot escape the frame; output
past 8192 bytes is truncated, so prefer `buf_print` when the size
matters. `fmt.alloc_print(alloc, template, ...)` grows through your
allocator and returns a `collections.String`. And `io.stdout()`,
`io.stderr()`, and `io.stdin()` return real `Writer` and `Reader`
values: `fmt.write(bd, writer, ...)` accepts any `io.Writer`, by
value or by `&writer`, not just the standard streams.

## Numbers: `math`

The `math` package is freestanding: no libm dependency, integer
helpers exact. The float functions are a faithful port of the Rust
compiler-builtins libm (musl-grade algorithms), so accuracy is
per-function: typically within a few ulp of the exact result, and
the families named below as correctly rounded are exact to the last
bit. There is no errno, no floating-point exception flags, and no
dynamic rounding mode.

The generic helpers take the type explicitly, like every type function:
`math.abs(i64, -5)`, `math.min(i32, 3, 7)`, `math.max`, and
`math.clamp(T, x, lo, hi)`. Integer helpers include `gcd`, `pow_i64`, and
three overflow policies for `i64` arithmetic, so the choice is in the
name: `checked_add`/`checked_sub`/`checked_mul` return `?i64`, null on
overflow; `wrapping_add` and friends wrap deliberately, like the `+%`
operators from chapter 8; `saturating_add` and `saturating_sub` clamp at
the limits. Constants `math.PI`, `math.TAU`, and `math.E` are `f64`.
Float helpers include `floor`, `ceil`, `round`, `trunc`, `sqrt`, `exp`,
`log`, `sin`, `cos`, and `remainder`. Three helpers are VA extras
with no libm counterpart: `pow_f64(x, exp)` raises to an integer
exponent by squaring, and `is_nan` and `is_inf` are predicates. The basic and
rounding families are exact IEEE operations, ported from the Rust
compiler-builtins libm: `fabs`, `copysign`, `fdim`, `fmin`/`fmax`,
`fminimum`/`fmaximum`, `fminimum_num`/`fmaximum_num`, `nextafter`,
`trunc`, `floor`, `ceil`, `round` (ties away from zero), and
`rint`/`roundeven` (ties to even; VA has no dynamic rounding mode),
and the exponent family `scalbn`/`ldexp`, `frexp` and `modf`
(returning tuples, `[fraction, exponent]` and `[fraction, integral]`),
and `ilogb`. `fmod` is the truncating remainder (sign of the
dividend) and `remainder` the IEEE remainder (quotient rounded to
nearest, ties to even), with `remquo` returning the remainder and
the quotient's low bits as a tuple. `sqrt`, `cbrt`, `hypot`, and
`fma` (fused multiply-add, rounded once) are correctly rounded,
except `hypot_f32`, which is within 1 ulp, matching upstream. The
exponential family `exp`, `exp2`, `exp10`, `expm1`, and `exp2m1`, the
logarithm family `log`, `log2`, `log10`, `log1p`, and `log2p1`, and
`pow` are ported from the same libm and are within a few ulp;
`exp2m1` and `log2p1` (CORE-MATH) are correctly rounded. The
hyperbolic family `sinh`, `cosh`, `tanh` and their inverses
`asinh`, `acosh`, `atanh` is ported from the same libm and is
within a few ulp; `acosh(x)` for `x < 1` and `atanh(x)` for
`|x| > 1` return NaN, and `atanh(1)` and `atanh(-1)` return
positive and negative infinity.
The trigonometric family `sin`, `cos`, `tan`, `sincos` (returning
`[sin, cos]` as a tuple), `asin`, `acos`, `atan`, and `atan2` is
ported from the same libm, including its pi/2 argument reduction, so
large arguments stay accurate instead of losing the result to
cancellation. Angles are in radians. `asin` and `acos` return NaN
outside [-1, 1], and `sin`, `cos`, and `tan` of an infinity are NaN.
The special functions `erf` and `erfc` (the complementary error
function, computed directly so large arguments keep precision),
`tgamma` (the gamma function; poles at 0 and the negative
integers, overflow to infinity above about 171.63), and
`lgamma` (the natural log of the absolute gamma value) come
from the same port. `lgamma_r` returns `[value, sign]` as a
tuple, where sign is the sign of `gamma(x)` as `1` or `-1`;
there is no global sign variable to read afterwards.
The Bessel
functions `j0`, `j1`, and `jn` (first kind) and `y0`, `y1`, and `yn`
(second kind) are ported from the same libm; `jn` and `yn` take the
integer order first, as in `math.jn(2, 1.0)`. The second-kind
functions are defined for positive arguments: at zero they return
negative infinity, and for a negative argument they return NaN.
The Bessel functions are within a few ulp of the exact result
except near a zero of the result, where the ulp error is larger
while the absolute error stays tiny, as upstream notes.
Each has an `f64` form with the bare name and an `f32` form with the
type suffix, as in `math.fabs_f32(x)`. There is no errno and no
floating-point exception flags: results, including NaN and signed
zero, are reported through the returned value alone. Most of these are the
generic implementations, the same on every target. The hardware
spellings `@sqrt`, `@fabs`, `@ceil`, `@floor`, `@trunc`, `@rint`,
and `@fma` exist as intrinsics where the declared target guarantees
the instruction, with feature facts to branch on; see
[Appendix B](appendix-b-intrinsics.md). `math.sqrt` and
`math.sqrt_f32` select the hardware square root on x86_64,
aarch64, and wasm32 and use the generic implementation
elsewhere. On aarch64, `math.rint` and `math.rint_f32` likewise
select the hardware round-to-nearest-even instruction, while
aarch64 `math.ceil`, `math.floor`, and `math.trunc` stay
generic. On wasm32,
`math.fabs`, `math.ceil`, `math.floor`, `math.trunc`, and
`math.rint` (and their `_f32` forms) likewise select the exact
core WebAssembly operations; `math.round`, `math.roundeven`, and
wasm32 `math.fma` stay generic. `math.fma` and
`math.fma_f32` select the hardware fused multiply-add on
aarch64, and on x86_64 only when the declared CPU level
includes it, as with `--cpu x86-64-v3`; baseline x86_64
builds keep the generic implementation and require no FMA CPU. The results are the same
correctly rounded values; only a NaN result's payload and sign may
differ on a hardware path.

```va
const fmt = @import("fmt")
const math = @import("math")

fn main(): void | error {
    fmt.println("abs {} min {} max {} clamp {}", [math.abs(i64, -5), math.min(i32, 3, 7), math.max(i32, 3, 7), math.clamp(i32, 99, 0, 42)])?
    fmt.println("gcd {} pow {} checked {} overflow {}", [math.gcd(48, 36), math.pow_i64(2, 10), math.checked_mul(6, 7).?, math.checked_add(9223372036854775807, 1) == null])?
    fmt.println("sat {} wrap {}", [math.saturating_add(9223372036854775807, 1), math.wrapping_add(9223372036854775807, 1)])?
    fmt.println("floor {} ceil {} round {} sqrt {}", [math.floor(-1.5), math.ceil(-1.5), math.round(2.5), math.sqrt(16.0)])?
    fmt.println("sin {} cos {} exp {} log {}", [math.sin(math.PI / 2.0), math.cos(math.PI), math.exp(1.0), math.log(math.E)])?
    const sc = math.sincos(0.0)
    fmt.println("tan {} asin {} atan2 {} sincos {} {}", [math.tan(0.5), math.asin(0.5), math.atan2(1.0, 1.0), sc.0, sc.1])?
    fmt.println("powf {} rem {} nan {} inf {}", [math.pow_f64(2.0, -2), math.remainder(7.5, 2.0), math.is_nan(0.0 / 0.0), math.is_inf(1.0 / 0.0)])?
    fmt.println("sinh {} cosh {} tanh {}", [math.sinh(1.0), math.cosh(1.0), math.tanh(1.0)])?
    fmt.println("asinh {} acosh {} atanh {}", [math.asinh(1.0), math.acosh(2.0), math.atanh(0.5)])?
    fmt.println("erf {} gamma {} sign {}", [math.erf(1.0), math.tgamma(5.0), math.lgamma_r(-0.5).1])?
    fmt.println("j0 {} y0 {} jn {} yn {}", [math.j0(1.0), math.y0(1.0), math.jn(2, 1.0), math.yn(2, 1.0)])?
    return
}
```

```text
abs 5 min 3 max 7 clamp 42
gcd 12 pow 1024 checked 42 overflow true
sat 9223372036854775807 wrap -9223372036854775808
floor -2 ceil -1 round 3 sqrt 4
sin 1 cos -1 exp 2.718282 log 1
tan 0.546302 asin 0.523599 atan2 0.785398 sincos 0 1
powf 0.25 rem -0.5 nan true inf true
sinh 1.175201 cosh 1.543081 tanh 0.761594
asinh 0.881374 acosh 1.316958 atanh 0.549306
erf 0.842701 gamma 24 sign -1
j0 0.765198 y0 0.088257 jn 0.114903 yn -1.650683
```

## Time and text: `time` and `string`

The `time` package converts between civil dates and day counts, does
duration math, and reads both clocks: `time.now_monotonic()` for
measuring elapsed time, `time.now_wall()` for timestamps.
`time.Duration` is opaque, built with `time.Duration.from_nanos(n)`,
`from_micros`, `from_millis`, or `from_seconds`, combined with
`add(other)` and `sub(other)`, and read back with `nanos()`,
`micros()`, `millis()`, and `seconds()` totals. `time.Instant` is
opaque too, a point in time on one clock's scale; only differences
between instants from the same clock are meaningful, through
`add(duration)` and `diff(other)`, with `nanos()` for the raw reading
and `time.Instant.from_nanos(n)` for values from elsewhere. The unit
constants are `time.NANOS_PER_MICRO`, `NANOS_PER_MILLI`, and
`NANOS_PER_SECOND`. For dates, `time.days_from_civil(y, m, d)` and
`time.Date.from_days(n)` convert both ways (day 0 is 1970-01-01),
`add_days(n)` and `diff_days(other)` do date arithmetic, `is_leap` and
`days_in_month` answer calendar questions, `weekday()` returns 0 for
Sunday through 6 for Saturday, and `format_iso(buf)` writes
`YYYY-MM-DD` into your buffer. `time.Date` is plain data, so its
`year`, `month`, and `day` fields stay public. The `math` package is
plain functions (`math.sqrt`, `math.gcd`, and friends) with
`SCREAMING_CASE` constants `math.PI`, `math.TAU`, and `math.E`; there
is no receiver to put them on.

The `string` package is the checked boundary between bytes and text.
`string.validate(bytes)` and `string.is_valid(bytes)` check UTF-8;
`string.from_bytes(bytes)` converts to `str` or returns
`string.Utf8Error.InvalidUtf8`. `char_count(s)` counts code points, which
is not the same as `s.len` counting bytes. `decode(s, i)` returns the
code point at a byte offset and the next offset, as an optional tuple, or
null at the end; `encode(buf, code)` writes a code point as UTF-8.
`starts_with`, `ends_with`, and `index_of` (byte offset of the first
occurrence, or null) cover searching, and `ascii_upper`/`ascii_lower`
convert case into your buffer. Nothing in the package allocates.

```va
const fmt = @import("fmt")
const time = @import("time")
const string = @import("string")

fn main(): void | error {
    const date = time.Date.from_days(11016)
    var date_buf: [16]u8
    fmt.println("date {} weekday {} leap {} dim {}", [date.format_iso(date_buf[0..16])?, date.weekday(), time.is_leap(2000), time.days_in_month(2024, 2)])?
    fmt.println("days {} diff {} plus {}", [time.days_from_civil(2000, 2, 29), date.add_days(1).diff_days(date), date.add_days(1).format_iso(date_buf[0..16])?])?

    const d = time.Duration.from_seconds(2).add(time.Duration.from_millis(500))
    fmt.println("duration ms {} s {}", [d.millis(), d.seconds()])?
    const t0 = time.Instant.from_nanos(1000000000)
    const t1 = t0.add(time.Duration.from_seconds(2))
    fmt.println("instant diff s {}", [t1.diff(t0).seconds()])?

    var buf: [32]u8
    var buf2: [32]u8
    fmt.println("upper {} lower {} count {}", [string.ascii_upper(buf[0..32], "va")?, string.ascii_lower(buf2[0..32], "VA")?, string.char_count("hello")])?
    fmt.println("starts {} ends {} index {}", [string.starts_with("hello", "he"), string.ends_with("hello", "lo"), string.index_of("hello", "ll").?])?
    fmt.println("valid {} invalid {} from {}", [string.is_valid([104, 105]), string.is_valid([0xFF]), string.from_bytes([104, 105])?])?
    const decoded = string.decode("A", 0).?
    fmt.println("decode {} next {}", [decoded.0, decoded.1])?
    const n = string.encode(buf[0..32], 0x20AC)?
    fmt.println("encode bytes {} valid {}", [n, string.is_valid(buf[0..n])])?
    fmt.println("bad from_bytes {}", [@is_error(string.from_bytes([0xFF]))])?
    return
}
```

```text
date 2000-02-29 weekday 2 leap true dim 29
days 11016 diff 1 plus 2000-03-01
duration ms 2500 s 2
instant diff s 2
upper VA lower va count 5
starts true ends true index 2
valid true invalid false from hi
decode 65 next 1
encode bytes 3 valid true
bad from_bytes true
```

## Hosted packages: `fs`, `os`, `process`

Blocking operations take a `backdrop.Backdrop` as their first
parameter, so cancellation is visible in every signature that can
wait. That backdrop-first shape is why `fs.read(bd, file, buf)`,
`fs.write(bd, file, data)`, `process.wait(bd, child)`, and
`thread.sleep(bd, duration)` stay plain functions for now: the
backdrop leads, not the receiver. Cancellation rides beside each
package error set as `backdrop.BackdropError`: there is no
`FsError.Canceled`, `ProcessError.Canceled`, or `OsError.Canceled`.
`fs` opens, reads, writes, seeks, renames, and removes files.
`file.reader()` and `file.writer()` take owning streams,
`fs.FileReader` and `fs.FileWriter`, by duplicating the file
descriptor: construction is fallible (`fs.FileReader | fs.FsError`,
with every duplication failure reported as `FsError.Other`), the
stream must be closed exactly once, and closing the `File` does
not close the stream or the other way round. A stream is not an
`io.Reader` or `io.Writer` and does not convert to one in safe
code, because a copyable erased view could outlive the stream
close and read or write through a reused descriptor number; the
stream methods are called directly, with the backdrop passed per
call and never stored in the stream. The duplicate refers to the
same open file description as the `File`, so offset, file status
flags such as append and nonblocking, and access mode are shared
between the `File` and its streams, while close-on-exec is set on
the duplicate itself. Direction is not checked at construction:
a reader over a write-only file constructs successfully and its
first read fails, and a writer over a read-only file fails its
first write. `io.stdin()`, `io.stdout()`, and `io.stderr()` are
unchanged copyable views with no close obligation. Metadata operations check the backdrop
before and after, because a block inside the kernel, such as a hung
network filesystem, cannot be cancelled. `fs.exists(bd, path)`
returns `bool | backdrop.BackdropError`. `fs.write_file(bd, path,
data)` replaces a file atomically: the data goes to a unique
temporary file in the same directory, and only after the write and
the close both succeed is it renamed over `path`. A failed or
cancelled write, a close error, or a failed rename leaves the
previous contents untouched and removes the temporary file, so a
reader never sees a truncated half-write. The replacement is a new
file with mode 0644 masked by the process umask: the previous
file's permissions, ownership, and inode are not preserved, a
symlink at `path` is replaced itself rather than followed, and
other hard links keep the old contents. `fs.create_new(bd, path)`
is the exclusive building block underneath: it creates a file for
writing and fails with `FsError.AlreadyExists` instead of
truncating an existing one, unlike `fs.create`. Cancelling
`process.wait(bd, child)` stops waiting and never kills the child,
which stays waitable afterwards: the child is consumed when it is
successfully reaped, not when a wait is attempted, so a cancelled
or deadline-expired wait hands the handle back inside the
`WaitOutcome`, and an interrupted wait preserves ownership. A wait
that reaches the operating system and completes or errors consumes
the handle either way, with the error returned and the handle not
restored. `thread.sleep(bd, duration)` wakes
on cancel or deadline. `file.close()` takes no backdrop: closing is
cleanup, and it consumes the handle whether the operating system
reports success or an error. `file.close()`,
`process.wait(bd, child)`, and `child.kill(signal)` need no
`unsafe` block. `File.fd` and
`Child.pid` are private, read through `file.fd()` and `child.pid()`
when FFI or logging needs the number, so safe code cannot forge a
descriptor or a pid. `backdrop.Backdrop`, `backdrop.OwnedBackdrop`,
and `backdrop.CancelSource` fields are private for the same reason;
`child()`, `with_deadline`, `with_timeout`, `is_done()`, and
`check()` are the view methods, `backdrop()`, `clone()`, and
`close()` are the owned-handle methods, and `cancel()` and
`close()` are the source methods. `backdrop.with_cancel(alloc)`
allocates the node from `alloc` and returns the owned handle and
source, or `mem.AllocError`; the node storage is retained until
that allocator is torn down, and only the final owned close
cancels (chapter 12 has the full ownership story). `os` and
`thread` have no state to hide, so their functions stay plain. `os.arg(index)` and `os.env(name)` return `str | os.OsError`:
`os.OsError.NotFound` means out of range or unset, and
`os.OsError.InvalidUtf8`
means the platform bytes were not valid UTF-8, so invalid text
never becomes a `str`. `os.cwd` reports the same error. `os`
also reports `os.cpu_count()` from the scheduler affinity mask (so container CPU
limits count, not just hardware), exposes `os.errno()` for FFI code,
and can exit the process. `process.spawn` runs an executable directly
with no shell and no PATH search; `process.run` spawns and waits in
one call. `time.now_monotonic()` never goes backwards and is the
clock for measuring; `time.now_wall()` is nanoseconds since the Unix
epoch and can jump.

```va
const backdrop = @import("backdrop")
const fs = @import("fs")
const os = @import("os")
const process = @import("process")
const thread = @import("thread")
const time = @import("time")
const io = @import("io")
const fmt = @import("fmt")
const mem = @import("mem")

fn main(): void | fs.FsError | io.IoError | process.ProcessError | mem.AllocError | backdrop.BackdropError {
    const bd = backdrop.root()
    fs.write_file(bd, "/tmp/va-book.txt", mem.bytes_from_str("hello files"))?
    var buf: [64]u8
    const file = fs.open(bd, "/tmp/va-book.txt")?
    defer { _ = file.close() }
    const n = fs.read(bd, file, buf[0..64])?
    _ = fs.remove(bd, "/tmp/va-book.txt")
    var out = io.stdout()
    fmt.write(bd, &out, "read {} cpus {} workers {}\n", [unsafe { mem.str_from_bytes_unchecked(buf[0..n]) }, os.cpu_count() >= 1, thread.worker_count() >= 1])?
    var text_buf: [64]u8
    const n2 = 42
    fmt.println("{}", [fmt.buf_print(text_buf[0..64], "buf {n2}")?])?
    fmt.println("{}", [fmt.frame_print("frame {n2}")])?
    var storage: [0]str
    const code = process.run(bd, "/bin/true", storage[0..0])?
    const t0 = time.now_monotonic()
    fmt.println("child {} clock {}", [code, time.now_monotonic().nanos() >= t0.nanos()])?
    return
}
```

```text
read hello files cpus true workers true
buf 42
frame 42
child 0 clock true
```

Owning streams in use. The writer and reader below are separate
descriptors over one open file description, so the reader sees
the offset the writer left behind until it seeks back to the
start; either handle could be closed first without affecting the
other:

```va
const backdrop = @import("backdrop")
const fs = @import("fs")
const fmt = @import("fmt")
const mem = @import("mem")

fn main(): void | error {
    const bd = backdrop.root()
    const file = fs.create(bd, "/tmp/va-book-stream.txt")?
    defer { _ = file.close() }
    var writer = file.writer()?
    defer { _ = writer.close() }
    writer.write_all(bd, mem.bytes_from_str("streamed"))?
    writer.flush(bd)?
    var reader = file.reader()?
    defer { _ = reader.close() }
    _ = reader.seek(bd, fs.SeekFrom.Start, 0)?
    var buf: [16]u8
    const n = reader.read(bd, buf[0..16])?
    fmt.println("stream {} {}", [n, unsafe { mem.str_from_bytes_unchecked(buf[0..n]) }])?
    _ = fs.remove(bd, "/tmp/va-book-stream.txt")
    return
}
```

```text
stream 8 streamed
```

Closing a stream consumes it whether the operating system
reports success or an error, and there is no retry: after a
failed close the descriptor state is ambiguous, so the handle is
not restored. Capture the results that matter before closing,
then report the first failure:

```va-fragment
const wrote = writer.write_all(bd, data)
const closed = writer.close()
if @is_error(wrote) { return wrote }
return closed
```

`writer.flush(bd)` is a documented no-op for a file writer: a
`FileWriter` buffers nothing, so flush checks the backdrop and
succeeds, catches no delayed write error, and is not durability.
There is no `sync()` operation in this version, so nothing here
promises data has reached stable storage. Deferring the close
right after construction covers early returns and panic unwind,
at the cost of discarding the close result, so use the explicit
form when a close error must be reported.

Formatted output to a file stream goes through a buffer, because
`fmt.write` takes an erased `io.Writer` that a `FileWriter` is
not: format with `fmt.buf_print` or `fmt.alloc_print`, then
`writer.write_all(bd, mem.bytes_from_str(text))`. A stream also
has `read_exact` or `write_all`, `seek`, `size`, and `fd()` for
FFI. `size()` reports the operating system file size, which is
success with 0 for a pipe, socket, terminal, or most devices, not
an error and not end of file. When `read_exact` fails partway,
the bytes already read stay in the front of your buffer and the
offset has advanced, but the error carries no count, so use
`read` in a loop when partial progress matters.

## Threads, synchronization, and cancellation: `thread`, `sync`, `backdrop`

These three packages are the subject of
[Concurrency](12-concurrency.md); here is the shape of each, so the
table at the top of this chapter is complete. `thread` is hosted
only. `thread.spawn` and `thread.scope` are compiler forms that start
1:1 OS threads and join them; the package around them provides
`sleep(bd, duration)`, `yield_now()`, `worker_count()`,
`current_id()`, and `parallel_chunks`. There is no hidden thread pool
and no async runtime.

`sync` provides the concrete atomic types with explicit `Ordering`
values, `fence`, and the blocking primitives: `Mutex(T)`, `RwLock(T)`,
`Frozen(T)`, bounded and unbounded channels, `BytesChannel`, `Once`,
`OnceValue(T)`, `Semaphore`, `WaitGroup`, and `Condvar`. Their storage
comes from an explicit `mem.ThreadSafeAllocator`, or from the page
allocator through the `init_page` constructors; nothing allocates
hiddenly. Handles are must-consume: copying one is a move, `share()`
makes another handle, and `deinit()` or `close()` finishes each handle
exactly once. Those finishing calls are sinks, so a `?` on an exit path
between creating a handle and finishing it is rejected; defer the
finish right after creation, as here:

```va
const fmt = @import("fmt")
const sync = @import("sync")
const backdrop = @import("backdrop")

fn main(): void | error {
    var m = sync.Mutex(i32).init_page(41)?
    defer m.deinit()
    const value = m.get(backdrop.root())?
    fmt.println("{}", [value + 1])?
    return
}
```

```text
42
```

`backdrop` is the cancellation package. A `backdrop.Backdrop` is a
non-owning, copyable view: it is what blocking functions take as their
first parameter, `backdrop.root()` is never cancelled, and `child()`,
`with_timeout`, and `with_deadline` derive views from it. Ownership
lives in the split pair from `backdrop.with_cancel(alloc)`: an
`OwnedBackdrop` handle, which can be cloned and must be closed
exactly once, and the single `CancelSource`, which fires the signal
with `cancel()` and is finished with `close()`. Only the final owned
close cancels on its own; an explicit source cancel or close cancels
immediately. Chapter 12 has the full ownership story, including why
the node storage is retained until its allocator is torn down.

Status note: the hosted layer is implemented on Linux (x86_64 and
aarch64) over raw syscalls, including cancellation wake for pipes,
sockets, terminals, sleep, and process wait. On macOS, Windows, and
WASI the signatures check, but cancellation wake behaviour is
unverified: a blocked read, write, or wait there may not wake until
it completes on its own, and the same applies to parking and waking
in the `sync` primitives. Freestanding targets get backdrop checks
and the in-memory adapters; the hosted-only packages (`fs`, `os`,
`process`, `thread`) are rejected at import time there. There is
no `net` package: networking is deferred by design, not merely
unwritten.

## What is not here yet

Honest status, so you do not design around packages that do not exist:

- No `net` package. The hosted layer is implemented on Linux;
  macOS, Windows, and WASI cancellation wake is unverified, as noted
  above.
- The `sync` package has atomics and the blocking primitives, as
  [Concurrency](12-concurrency.md) says. Container values cannot
  be channel elements or mutex payloads yet.
- No `debug` package, and `testing` is only the failing allocator so
  far. Test and bench blocks are language and tooling features
  (chapter 14).
- No buffered reader or writer in `io`: there is no `BufReader` or
  `BufWriter` yet. Stdout is the one buffered stream, line-buffered
  on a terminal and block-buffered otherwise, flushed on exit, on
  error return from `main`, and before a panic message.

When a package you need is missing, the options are the ones this book
has used throughout: build the small piece you need from slices, structs,
and explicit allocators, or cross to the operating system through FFI
(chapter 13) with the boundary visible in the source.

## Common mistakes

- **Annotating where inference already knows.** A binding inferred
  from a constructor, an alias constructor such as
  `collections.Bytes.init(alloc)`, or a function returning a generic
  instantiation such as `fs.read_file(...)` carries the full type,
  and method calls resolve from the receiver. An annotation is only
  needed when you want to pin a different type than the initializer
  produces.
- **Letting the allocator state die first.** The `Allocator` value borrows
  the `Fixed` or `Arena` it came from, and containers borrow the
  allocator. Declare storage, then allocator, then containers, and tear
  down in reverse. Resetting a fixed buffer or arena invalidates
  everything allocated from it, including lists still holding views into
  it.
- **Treating `OutOfMemory` as impossible.** With caller-provided storage
  it is an ordinary outcome: a full fixed list, a fixed writer
  with no room, a format buffer one byte short. Propagate it with `?` or
  handle it; do not unwrap past it.
- **Reaching for the backing storage.** A list's fields are private;
  `view()` is the live elements, `len()` the count, and `cap()` the
  capacity. Iterate `view()` or index below `len()`.
- **Expecting a default hash.** `Map` construction takes hash and
  equality explicitly, or uses the `str` or `i64` constructors.
  There is no hashing of arbitrary keys behind your back, and the
  entry buffer for the fixed forms must be zeroed and preferably a
  power of two in length.
- **Viewing untrusted bytes as text.** `mem.str_from_bytes_unchecked` is
  for bytes your code produced. Bytes from outside go through
  `string.from_bytes`, which validates UTF-8 and returns an error instead
  of a lying `str`.
- **Assuming float math is correctly rounded.** Most `math` float
  helpers land within a few ulp of the exact result; only the families
  named above as correctly rounded are exact to the last bit. Compare
  with a tolerance unless the function is one of those.

## Summary

- The library is VA source imported by short names, with no prelude and
  no `std.` prefix. Fourteen packages exist, each a `va.toml` plus
  `lib.va` entry package: `mem`, `collections`, `sync`,
  `backdrop`, `io`, `fmt`, `math`, `time`, `string`, and `testing`
  import in freestanding builds, and `fs`, `os`, `process`, and
  `thread` are hosted only.
- Allocators are explicit values: `mem.heap.fixed` over your buffer,
  `mem.heap.arena` growing over a backing allocator, `mem.heap.page` asking the
  OS for pages, `mem.heap.gpa` for general use across threads, and
  `mem.heap.debug` checking the contract during development.
  `testing.failing` injects out-of-memory failures. Failure is
  `mem.AllocError`, never null. `mem.ThreadSafeAllocator` puts thread
  safety in the type for the `sync` primitives.
- `collections.List(T)` and `collections.Map(K, V)` are owning
  type functions; `collections.FixedList(T)` and
  `collections.FixedMap(K, V)` are their fixed-storage
  counterparts over a caller buffer. Owning containers, `String`
  and `Bytes` included, are must-consume: copying moves, exactly
  one `deinit()` inside `unsafe` is owed however they were
  allocated (arena-backed ones deinit before the reset), and a
  by-value parameter takes ownership, so read-only helpers take
  `*collections.List(T)` or a slice view such as `xs.view()`.
  Fixed containers owe nothing, are copyable, and convert with
  `to_owned(alloc)`. `FixedString` and `FixedBytes` are the fixed
  text and byte forms. A must-consume element or map value,
  nested owning containers included, is admitted and finished
  recursively at teardown; retained optional, error-union,
  slice, and unannotated aggregate forms, must-consume keys,
  and handles in fixed storage stay E0517.
- `io.Reader` and `io.Writer` are explicit interface values with
  in-memory adapters and hosted standard streams; `fmt` formats into
  buffers, frames, allocators, and any writer under the
  compiler-checked print family.
- `math` needs no libm and says its accuracy plainly. `time` does
  calendar and duration arithmetic and reads both clocks. `string` is
  the checked UTF-8 boundary between bytes and text.
- `thread`, `sync`, and `backdrop` are chapter 12 in full: OS threads
  with must-consume handles, atomics and blocking primitives over an
  explicit thread-safe allocator, and cancellation through the
  `Backdrop` view and `OwnedBackdrop` pair.
- Hosted `fs`, `os`, `process`, and `thread` exist on Linux, with
  macOS, Windows, and WASI wake behaviour unverified; `net` and
  `debug` do not exist yet, and `testing` is only the failing
  allocator.

Next, [Concurrency](12-concurrency.md) covers threads, structured scopes,
and cancellation. The allocator and container patterns from this chapter
are the ones concurrent programs use to give each thread its own storage
instead of sharing mutable state.

## Exercises

1. Build a word counter: split a fixed `str` on spaces by scanning bytes,
   count occurrences in a `collections.FixedMap(str, i32).str_on_buf` map, and print the count for
   one word. Size the entry buffer so `put` never fails, then shrink it
   until it does and handle the error.
2. Write a function that takes a `mem.Allocator` and returns a
   `collections.List(i32)` of the first `n` squares. Call it with a fixed
   allocator, print the list through `view()`, and `deinit` it. Then call
   it with an arena: `deinit` the list first, then reset the arena, and
   confirm that forgetting the `deinit` is a compile error either way.
3. Format a line of text three ways: with `fmt.println`, with
   `fmt.write_str` and `fmt.write_i64` into a fixed writer, and with
   `fmt.format_i64` into a buffer. Confirm all three produce the same
   bytes.
4. Use `time` to print the weekday of your birthday and the number of
   days between two dates you choose. Check the weekday against a
   calendar you trust.
