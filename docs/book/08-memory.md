# Memory

VA manages memory explicitly. There is no garbage collector, no reference counting inserted by the compiler, and no hidden allocator: if a program needs memory beyond the current function call, the code says where it comes from. In exchange, the compiler checks the things it can prove: frame memory cannot escape the call that owns it, indexing is bounds-checked, arithmetic overflow panics instead of wrapping, and the operations that can break those guarantees sit inside `unsafe` blocks where an auditor can grep for them.

This chapter covers frame regions and slices, escape analysis, allocators, closures, pointers, globals, checked arithmetic, and the exact boundary of `unsafe`. Errors and optionals from [Errors and optionals](07-errors-and-optionals.md) appear throughout, because allocation failure is an error like any other. Examples either print their result or return it as the process exit code; when a program returns `42`, that is the answer to check.

## Frames: where locals live

Every function call gets a frame region: storage that belongs to that call and is reclaimed in one step when the call returns. Locals, arrays, and structs live in the frame of the function that declares them. There are no destructors and no per-value cleanup; when the call ends, the whole region goes away. `defer` (see [Errors and optionals](07-errors-and-optionals.md)) is how you release anything that is not frame memory.

Values copy. Assigning an array to a new name copies its elements, so the two arrays are independent afterwards:

```va
fn main(): i32 {
    var a = [40, 2]
    var b = a
    b[0] = 1
    return a[0] + a[1]
}
```

This program exits with code 42: writing through `b` does not touch `a`. Structs copy the same way (see [Structs, enums, and methods](06-structs-enums-methods.md)). The types that do not copy their contents are the view types: slices, strings, and pointers, which refer to memory owned by someone else.

## Slices and strings are views

A slice `[]T` is a pointer plus a length: a view into memory that lives somewhere else. Taking a slice of an array does not copy the elements, and writing through the slice writes the original:

```va
fn main(): i32 {
    var a = [40, 2]
    var view = a[0..2]
    view[0] = 41
    return a[0] + 1
}
```

This program exits with code 42. `a[0..2]` is the half-open range from index 0 up to but not including index
2. Slicing is bounds-checked, like indexing: asking for `a[0..9]` on a three-element array panics with `index out of bounds` rather than producing a view of whatever follows in memory. Slicing a `const` array, or a field of a `const` struct, gives `[]const T`, so the view cannot write through it. Taking a mutable pointer to a `const` value requires `unsafe`, because there is no read-only pointer type yet.

A `str` is the same idea for text: a pointer plus a length, viewing bytes the string does not own. Slicing a string gives a smaller view, not a copy:

```va
fn main(): i32 {
    const s = "hello world"
    const part = s[0..5]
    return i32(part.len) + 37
}
```

This program exits with code 42. `.len` on a slice or string is a `usize`, and VA does not convert numeric types implicitly, hence the explicit `i32(...)`. String literals are views into the program's own read-only data, which is why a function can return one safely: the literal outlives every call, so the view never dangles.

## Passing views down

The everyday direction for a slice is downward: a caller lends its frame memory to a callee for the duration of one call. The callee can read and write through the view, and the caller sees the changes:

```va
fn bump(xs: []i32): void {
    xs[0] = xs[0] + 1
}

fn main(): i32 {
    var data = [41, 1]
    bump(data[0..2])
    return data[0] + data[1] - 1
}
```

This program exits with code 42. An array also converts to a slice of itself when passed where `[]T` is expected, so `bump(data)` works too; writing the range out is clearer when you mean only part of the array.

Downward lending is also how a callee produces variable-sized output without allocating: the caller provides the buffer, the callee fills it. This caller-provided-memory pattern is one of the three ways data outlives a call, and it needs no allocator at all:

```va
fn fill(out: []i32): void {
    out[0] = 20
    out[1] = 22
}

fn main(): i32 {
    var data = [0, 0]
    fill(data[0..2])
    return data[0] + data[1]
}
```

This program exits with code 42. The memory belongs to `main`'s frame the whole time; `fill` only borrows it. When you design an API, ask whether the caller can own the storage before reaching for an allocator.

## Escape analysis: frame memory stays home

What you cannot do is let a view of frame memory escape the call that owns it. Returning a slice of a local array would hand the caller a view into a frame that no longer exists, so the compiler rejects it. This fragment fails to compile:

```va-fragment
fn leak(): []i32 {
    var data = [1, 2, 3]
    return data[0..3]
}

fn main(): i32 {
    const xs = leak()
    return xs[0]
}
```

```text
error[E0510]: `data` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
```

The diagnostic names the honest options, and they are worth memorizing, because they are the whole memory model in one sentence:

1. **Return a copy.** Arrays and structs copy by value, so returning the array itself is fine; it is the view that cannot escape.
2. **Write into caller-provided memory**, as `fill` does above. The caller's frame outlives the call, so views of it are safe to use during the call.
3. **Allocate somewhere that lives longer**, through an explicit allocator, covered in the next section.

The same check catches the other escape routes. Returning the address of a local is rejected with the same diagnostic, and so is storing a frame slice into a global, even inside `unsafe`:

```va-fragment
var saved: []i32 = []

fn stash(): void {
    var data = [1, 2, 3]
    unsafe { saved = data[0..3] }
}
```

```text
error[E0510]: `data` points into the current function call and cannot escape via store through pointer, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
```

`unsafe` does not switch escape analysis off. It permits specific operations, listed later in this chapter; letting frame memory dangle is never one of them.

Putting a frame slice inside a heap container does not launder it. The container becomes frame-bound the moment the slice goes in, so returning the container is rejected, while using it inside the call is fine:

```va-fragment
const mem = @import("mem")
const collections = @import("collections")

fn leak(): collections.List([]i32) | error {
    var data = [1, 2, 3]
    var xs = collections.List([]i32).init(mem.heap.page())
    errdefer unsafe { xs.deinit() }
    xs.push(data[0..3])?
    return xs
}
```

```text
error[E0510]: `data` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
```

The same taint follows the value through helpers, generics, optionals, error unions, switch payloads, closures, and `defer` bodies. Copying the elements into the heap is the fix: `mem.dupe` of plain numbers returns storage that outlives the call, because the numbers were copied, not viewed.

## Allocators are explicit

When data must outlive the call that creates it, and the caller cannot provide the storage, the memory comes from an allocator: a value the caller passes in. A function that allocates says so in its signature by taking a `mem.Allocator` parameter, so no function allocates behind its caller's back, and tests can substitute an allocator that fails on demand or tracks every byte.

The allocator interface, `mem.Allocator`, is a struct with a context
pointer plus four function fields, the interface-as-value pattern from
[Structs, enums, and methods](06-structs-enums-methods.md): `alloc` hands
out bytes, `resize` tries to grow or shrink a buffer in place, `remap`
grows or shrinks and may move the buffer, and `free` releases one. The
fields are private, so safe code cannot forge an allocator from a
mismatched context and function set or call the raw vtable, which hands
out uninitialized memory. A concrete allocator builds one with
`mem.allocator_from_raw` inside `unsafe`, and an allocator wrapping a
backing allocator dispatches through `mem.allocator_raw_alloc`,
`mem.allocator_raw_resize`, `mem.allocator_raw_remap`, and
`mem.allocator_raw_free`, also inside `unsafe`. Safe code uses the `mem`
package helpers,
which initialize what they return, and the `mem.heap` namespace provides the
allocators themselves: `mem.heap.fixed(buf)` bumps through a caller-provided
buffer and rewinds it whole with `unsafe { fixed.reset() }`,
`mem.heap.arena(backing, capacity)` bumps through growing chunks from
another allocator and returns `Arena | mem.AllocError`, because
taking the first chunk can fail, `mem.heap.page()` asks the operating
system for whole pages, `mem.heap.gpa()` is the thread-safe
general-purpose allocator over those pages, and `mem.heap.debug(backing)`
wraps an allocator and detects contract violations during
development. Owner state is private and reached through receiver
methods: `fixed.allocator()`, `arena.allocator()`, `gpa.allocator()`,
and `debug.allocator()` hand out the `mem.Allocator` value. Where an
allocator must be shared across threads, the type says so:
`mem.heap.page_thread_safe()` and `gpa.thread_safe_allocator()` produce a
`mem.ThreadSafeAllocator`, whose fields are private so a
single-threaded allocator cannot be dressed up as one in safe code,
and `.allocator()` on it gives the plain `mem.Allocator` view. There is still no global heap: every
allocator is a value you create, pass around, and tear down. Every
`mem` helper takes it by value, `mem.alloc_slice(i32, alloc, 4)`,
never by pointer: copying the interface value is cheap, and the copy
still points at the same allocator state, which must outlive every
copy. Every allocator honors alignments up to `mem.max_align`, which
is 64 bytes: a typed allocation of a 64-aligned type such as
`vec(f64, 8)` comes back 64-aligned from the fixed, arena, page,
general-purpose, debug, and failing allocators alike, padding inside
the allocation when it must, and never returns a misaligned pointer
instead of an error. This complete program allocates typed values
through a fixed buffer:

```va
const mem = @import("mem")

fn main(): i32 {
    var storage: [4096]u8
    var fixed = mem.heap.fixed(storage[0..4096])
    defer unsafe { fixed.deinit() }
    var alloc = fixed.allocator()
    var xs = mem.alloc_slice(i32, alloc, 4)
    if @is_error(xs) { return 1 }
    var owned = xs
    owned[0] = 40
    owned[3] = 2
    var grown = unsafe { mem.resize_slice(i32, alloc, owned, 8) }
    if grown == null { return 2 }
    var ys = grown.?
    if ys[0] + ys[3] != 42 { return 3 }
    if ys[7] != 0 { return 4 }
    unsafe { mem.free_slice(i32, alloc, ys) }
    unsafe { fixed.reset() }
    return 42
}
```

This program exits with code 42. The rules that matter:

- `mem.alloc_slice(T, alloc, n)` returns `[]T | mem.AllocError`, zeroed.
  Allocation failure is an ordinary error value (see
  [Errors and optionals](07-errors-and-optionals.md)): `OutOfMemory` when
  the backing storage cannot satisfy the request or the size computation
  overflows, `InvalidAlignment` when an alignment is not a power of two.
  Never a null pointer, never a panic. Propagate it with `?` or handle it.
  `mem.create(T, alloc)` and `mem.destroy` are the single-value pair,
  `mem.dupe` copies a slice into fresh storage, and `mem.dupe_str` does
  the same for text.
- Zeroing is only sound for some types. A type is zero-valid when its
  all-zero bytes are a valid value: integers, floats, `bool`, slices,
  optionals, and structs of zero-valid fields qualify; pointers, function
  values, and enums with no variant at discriminant 0 do not. The
  compiler rejects a zeroing form for such a type at compile time,
  naming the type or field (for example `mem.zeroed(F)` where `F` has
  no variant with discriminant 0), and `@is_zero_valid(T)` asks the
  same question directly (Appendix B). A struct whose fields are not
  accessible where you write the call is never zero-valid there, even
  when every field type would be: zeroing must not forge a value its
  constructor never made, so `mem.zeroed(fs.File)` and
  `mem.zeroed(sync.Mutex(i64))` are compile errors, while the module
  that defines a private-field type can still zero it. Types that are not zero-valid use the `_init`
  forms, such as `mem.alloc_slice_init`, with an explicit starting value.
  The uninitialized forms, `mem.alloc_slice_uninit` and
  `mem.create_uninit`, require `unsafe`, and reading that memory before
  initializing it is on you.
- Invalidation requires `unsafe`. Freeing (`mem.free_slice`,
  `mem.destroy`, `mem.free_str`), a successful resize, remap, or
  grow, resetting or deinitializing an allocator owner, and
  deinitializing a container all release or move storage that
  aliases may still point into, and the compiler cannot track
  copies. The unsafe block asserts unique owning provenance, the
  matching allocator, and no alias use afterwards; a wrong
  assertion is undefined behavior at that site. Allocation and
  container growth stay safe, unlike `mem.grow_slice`, which is in
  the unsafe family above: when a `List`, `Map`, or `String` grows,
  the replaced buffer is quarantined, retained until
  `unsafe { xs.deinit() }`, so a view taken before growth still
  points at valid memory, with stale contents, instead of dangling.
  The cost is retained memory, roughly one extra current capacity
  for doubling growth, and `retained_bytes()` on the container
  reports the current plus quarantined storage. Chapter 11 measures
  it.
- `mem.resize_slice` and `mem.remap_slice` return `?[]T`. Resize only
  succeeds in place; remap may move the block. After a successful resize,
  remap, or `mem.grow_slice`, the old slice value must not be used again:
  use the returned slice. After a failed resize or remap (`null`), the
  original slice is still valid and still yours. Grown elements are
  zeroed, or filled with the value in the `_init` forms. `grow_slice`
  returns an error union instead of an optional and falls back to
  allocate, copy, and free when in-place growth fails. On `mem.heap.fixed`
  and `mem.heap.arena`, resize and remap only work on the most recent
  allocation; anything older reports failure and stays valid.
- Empty allocations are dangling, never null: `mem.alloc_slice(T, alloc, 0)`
  succeeds with a zero-length slice whose pointer is aligned but points
  at nothing you may dereference, and freeing it is a no-op. The helpers
  never pass an empty allocation to the allocator's free or remap slots.
- `mem.alloc_bytes(alloc, len, align)` is the raw byte form, returning
  `[*]u8 | mem.AllocError`, zeroed. Its partners `mem.resize_bytes`,
  `mem.remap_bytes`, and `mem.free_bytes` require `unsafe`, as does
  `mem.alloc_bytes_uninit`. The length and alignment are passed back
  explicitly, so freeing needs no hidden bookkeeping in the allocation
  itself, but the caller must remember what it asked for, and freeing
  with a mismatched allocator, length, or alignment is a contract
  violation that can corrupt memory. With a fixed or arena allocator,
  individual frees do nothing and `unsafe { fixed.reset() }` or
  `unsafe { arena.reset() }` is the real reclamation, invalidating
  everything allocated so far at once.
- Allocator owners move, views borrow. `mem.heap.Gpa`, `mem.heap.Fixed`,
  `mem.heap.Arena`, `mem.heap.DebugAllocator`, and
  `testing.FailingAllocator` are owners: assigning one to another
  binding, passing it by value, returning it, or storing it in a
  struct field transfers the obligation to finish it, and the old
  binding cannot be used again. There is no owner copy. The erased
  `mem.Allocator` view from `owner.allocator()` is the copyable
  part: pass views to code that only allocates, pass `*mem.heap.Arena`
  (or the other owner pointer types) to code that must operate on
  the owner itself, and pass the owner by value only when the
  callee takes over finishing it. `unsafe { owner.deinit() }`
  consumes the owner and finishes it exactly once; forgetting an
  owner, overwriting a live one, or using one after a move or
  deinit is a compile error naming the binding. `reset()` and
  `reset_free()` only borrow: after a reset the owner still owes
  its deinit. A deferred or errdeferred deinit finishes the
  owner's current state at the exit where it runs, including
  allocations made through views after the defer was scheduled,
  so `defer unsafe { arena.deinit() }` right after creation is
  the normal pattern before `?` propagation points.
- Taking a view pins an inline owner. For `Fixed`, `Arena`,
  `DebugAllocator`, and `FailingAllocator`, the view points at
  the owner binding itself, so after `var alloc = arena.allocator()`
  the arena cannot move to another binding, into a struct, into a
  closure, or back to the caller; finish it where it stands, or
  move it before taking the view (error E0519 names both fixes).
  `mem.heap.Gpa` state lives behind a shared locked handle, so a Gpa
  may move after a view is taken and the view keeps working.
  Sharing a Gpa across threads goes through
  `gpa.thread_safe_allocator()` views while one thread keeps the
  owner and its deinit; the other owners are single-threaded and
  do not cross threads in safe code, and neither does the erased
  `mem.Allocator` view, whose thread-safety class is not in its
  type. Owners also cannot be elements of a `List`, `Map`, or
  sync payload yet; keep each owner in its own named binding or
  struct field and finish it explicitly.
- The view contract is exact: an allocator view borrows its
  owner. The owner must stay alive, at the same address, and not
  reset or deinited, for as long as the view, any copy of the
  view, any container holding the view, or any allocation made
  through the view may still be used. Reset and deinit are unsafe
  because the compiler cannot check this: by writing the unsafe
  block you assert that no view, copy, container, or allocation
  derived from this owner will be used after this point, on any
  thread. If that assertion is wrong, later use is undefined
  behavior, and the blame site is this reset or deinit. Tear down
  in reverse order: containers first, then the owner they
  allocated through.
- A zero owner is not an owner. `var arena: mem.heap.Arena` with no
  constructor carries no obligation: forgetting it, deiniting it,
  or overwriting it with a constructed owner are all defined,
  and allocating through its view reports out of memory. The
  same holds for zero `Fixed`, `DebugAllocator`, and
  `FailingAllocator`. A zero `mem.heap.Gpa` is different because its
  state handle is null: using its view, stats, or deinit panics
  with a message naming `mem.heap.gpa()`, in every build mode.
  `mem.heap.fixed(buf)` has a caller-alias contract: you keep a
  mutable alias of `buf`, the buffer must outlive the owner, its
  views, and its allocations, and writing through your alias
  while allocations are live writes into those allocations.
  After deinit, the buffer may be reused.
- Ownership of allocations is manual. Whoever holds a slice or pointer from an allocator
  frees it with the same allocator, or hands that duty to someone else
  explicitly. Declare the storage first, then the `Fixed` or `Arena`, then the
  things that allocate, and tear down in reverse order. The same lifetime rule covers
  handles that quarantine their storage in an allocator: an
  `OwnedBackdrop` node from `backdrop.with_cancel(alloc)` is retained
  until `alloc` is torn down, so the allocator must outlive every
  owned backdrop, cancel source, and derived `Backdrop` view, and
  unsafe teardown must not run while any of them is live
  ([Concurrency](12-concurrency.md) teaches the handles).
- `mem.copy(T, dst, src)` copies between equal-length slices, is
  overlap-safe, and returns nothing. Unequal lengths panic, in every
  optimize mode including release-fast, like an out-of-bounds index.
  `mem.set`, `mem.zero`, `mem.eql`, and the search helpers
  (`index_of`, `contains`, `starts_with`, `ends_with`, `count`,
  `reverse`, `swap`) work on slices without allocating. Read-only
  parameters are `[]const T`, so a mutable slice or
  `mem.bytes_from_str(text)` both fit.
- Byte reinterpretation is checked by type. `mem.bytes_as_slice(T, bytes)`
  returns `?[]T`, null when the length is not a multiple of the element
  size or the bytes are misaligned, and only compiles when every bit
  pattern of `T` is a valid value: `u32` and `[4]u8` qualify, `bool` and
  enums do not. A type with fields you cannot access where you write
  the call never qualifies, in either direction: bytes cannot become a
  `fs.File`, and a `collections.String` cannot be viewed as bytes to
  inspect its private storage. `mem.slice_as_bytes(T, xs)` views a slice as bytes and
  additionally requires `T` to have no padding, so padding bytes are
  never exposed. The unchecked forms, `bytes_as_slice_unchecked` and
  `slice_as_bytes_unchecked`, require `unsafe` and put validity on you.
  Forging a view from raw parts is likewise unsafe:
  `mem.slice_from_ptr`, `mem.str_from_bytes_unchecked`, and
  `mem.ptr_from_slice`, which turns a slice back into a many-item
  pointer, all require an `unsafe` block. Alignment helpers (`align_up`, `align_up_checked`,
  `align_down`, `is_power_of_two`, `is_aligned`) and endian read/write
  helpers (`read_u32_le`, `write_u64_be`, and the rest) round out the
  package; endian reads and writes panic on a too-short buffer, like
  bounds checks.

> Choosing an allocator: `fixed` for caller-provided storage and
> freestanding work, `arena` over `page` for phase-scoped allocation
> that frees in bulk, `gpa` for general allocation shared across
> threads, `page` directly for large blocks, and `debug` wrapped around
> any of them while developing. Chapter 11 teaches each one.

Most code should not allocate raw bytes. It should pass the allocator to
something that manages storage, above all the collections in
[The standard library](11-standard-library.md): a
`collections.List(i32)` created with `collections.List(i32).init(alloc)` grows
through the allocator and returns its storage with
`unsafe { xs.deinit() }`. The owning containers (`List(T)`,
`Map(K, V)`, `String`, and `Bytes`) are must-consume types
finished by `deinit()`, however they were allocated: copying one
moves it, forgetting one is a compile error on every exit path,
and finishing one twice is a compile error. The cleanup idiom is
explicit and checked: register `defer unsafe { xs.deinit() }`
right after construction, asserting no view taken from it is used
afterwards, or transfer it to a new owner. An arena does not
change the obligation. The per-request arena pattern is
deinit-then-reset: finish the containers built on the arena
(deferred deinits run at scope exit), then reset the arena inside
`unsafe` to reclaim everything else at once. Resetting first
would leave the containers pointing into reclaimed memory, and
skipping the deinits is exactly the forgotten-value error.
There are no destructors; the must-consume check is what makes a
forgotten container a compile error instead of a leak. Where no growth is
needed, the fixed-storage containers of chapter 11
(`collections.FixedList(T).on_buf(buf)` and its siblings) write
into a buffer you already own and owe no cleanup at all.

Frames plus caller-provided buffers still cover a great deal: parsers
that borrow their input, formatters that write into a caller's buffer,
and most fixed-size systems work. Allocation is for data whose lifetime
is genuinely dynamic: collections that grow, results that outlive their
producer, and per-request arenas.

## Closures capture copies

A closure is a function value that captures variables from its enclosing scope. Plain `fn` values capture by copy: the closure gets its own copy of each captured variable, and writes to a captured variable inside the closure do not write back to the original.

```va
fn apply(f: fn(x: i32): i32, v: i32): i32 {
    return f(v)
}

fn main(): i32 {
    const base = 40
    const add_base = fn(x: i32): i32 { return x + base }
    return apply(add_base, 2)
}
```

This program exits with code 42. Passing a closure downward, into a call that uses it and returns, is the normal pattern and needs no allocation: the captured copies live in the caller's frame.

Capture-by-copy has a consequence worth seeing once. This program exits with code 42, and the second call to `bump` returns 41 again, not 42, because each call starts from the captured copy:

```va
fn main(): i32 {
    var count = 40
    const bump = fn(): i32 {
        count = count + 1
        return count
    }
    const a = bump()
    const b = bump()
    if a == b { return count + 2 }
    return 1
}
```

The outer `count` is still 40 at the end. If a closure needs to mutate shared state, pass it a pointer or a slice and mutate through that, where the sharing is visible in the types.

A closure that captures nothing is just a function, and can be returned freely. A closure that captures cannot escape its frame, for the same reason a frame slice cannot: the captured copies live in the frame. This fragment fails to compile:

```va-fragment
fn make(): fn(x: i32): i32 {
    const base = 40
    return fn(x: i32): i32 { return x + base }
}
```

```text
error[E0510]: `closure` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
```

The type `fn[alloc](x: i32): i32` spells a closure whose environment is allocated, which is the intended way to return a capturing closure: the allocation is visible in the type, like an allocator parameter. The spelling is accepted in type position today, and a plain closure can be passed where `fn[alloc]` is expected:

```va
fn apply(f: fn[alloc](x: i32): i32, v: i32): i32 {
    return f(v)
}

fn main(): i32 {
    const base = 40
    const add_base = fn(x: i32): i32 { return x + base }
    return apply(add_base, 2)
}
```

This program exits with code 42.

> Status note: returning a capturing closure is currently rejected with the escape diagnostic above even when the return type is `fn[alloc]`. The allocated-environment form is designed but not yet implemented. Until then, keep closures downward, or return a struct holding the state plus a plain function that takes it.

## Pointers and `unsafe`

`&x` takes the address of a value, producing a `*T`. Reading or writing through a raw pointer requires an `unsafe` block:

```va
fn main(): i32 {
    var x = 40
    const p = &x
    unsafe { *p = *p + 2 }
    return x
}
```

This program exits with code 42. Taking the address is safe; dereferencing is not, because the compiler cannot prove the pointer still points at live memory of the right type. Outside `unsafe`, the same dereference is a compile error. This fragment fails to compile:

```va-fragment
fn main(): i32 {
    var x = 42
    const p = &x
    return *p
}
```

```text
error[E0400]: raw pointer dereference requires an unsafe block
```

A `*T` cannot be offset: pointer arithmetic on a single-item pointer is rejected, in `unsafe` too. Pointer-plus-length work belongs in slices, which carry their bounds with them. The many-item pointer `[*]T`, which is what raw allocation returns, is the raw form for memory whose length the program tracks itself; indexing it is an `unsafe` operation, and getting the length wrong is on you. Prefer `[]T` everywhere a length exists.

Absence is expressed with optionals, as in [Errors and optionals](07-errors-and-optionals.md): a pointer that may not exist is `?*T`, either `null` or a `*T` value. Check for `null` first, or unwrap with the binding form; `maybe.?` yields the `*T` and panics if the optional is `null`. Assigning `null` where a plain `*T` is expected is a compile error, so safe code has no null pointers to check for, because the type system already asked. `?*T` occupies one pointer, with `null` as address 0.

There are no pointers into optionals. `&maybe.?` is rejected, even in `unsafe`, because assigning `null` to `maybe` afterwards would leave that pointer dangling. The same goes for a field of the payload, `&maybe.?.field`, and for a pointer-receiver method call on the payload, which would take its address implicitly. Copy the value out first (`var value = maybe.?`, then `&value`), or store the pointer in the optional itself as `?*T`.

Unions follow the same rule. Narrowing an error union with `@is_error`, or a general union with `is`, lets you read the payload, but it does not make the payload place addressable: `&u.inner` where `u` is a narrowed `Big | E` is rejected, even in `unsafe`, because assigning another variant afterwards would leave the pointer reading stale payload storage. A pointer-receiver method call on a narrowed union value is rejected for the same reason. Taking the address of the whole union, `&u`, is fine; its type is `*(Big | E)`, so it cannot be read as a `*Big`. Copying the payload out after the check, then taking `&value`, is the way to get a payload pointer.

## Globals

A `const` at module level is a compile-time constant and reads freely. A mutable module global, `var` at module level, is shared state that any function can touch, which is exactly the kind of thing that races and surprises; reading or writing one requires `unsafe`:

```va
var g: i32 = 40

fn main(): i32 {
    unsafe { g = g + 2 }
    return unsafe { g }
}
```

This program exits with code 42. Without the `unsafe` blocks, each access is rejected. This fragment fails to compile:

```va-fragment
var g: i32 = 42

fn main(): i32 {
    return g
}
```

```text
error[E0400]: accessing mutable module global `g` requires an unsafe block
```

The friction is the point. Prefer passing state as parameters, where the dependency is in the signature. When a global is genuinely right (a hardware register block, a process-wide counter), the `unsafe` blocks mark every access for reviewers, and [Concurrency](12-concurrency.md) covers what sharing one across threads requires.

## Checked arithmetic and bounds

The operations the compiler checks panic with a message and a backtrace, exit code 101, instead of producing a wrong answer quietly:

- Integer overflow. This fragment panics with `integer overflow`:

```va-fragment
fn main(): i32 {
    var x: i32 = 2147483647
    x = x + 1
    return x
}
```

- Out-of-bounds indexing and slicing, panicking with `index out of bounds`.
- Division by zero, panicking with `division by zero`.
- Unwrapping a `null` optional with `.?`, panicking with `unwrap of null optional` (see [Errors and optionals](07-errors-and-optionals.md)).

Each of these panics runs the enclosing `defer` blocks before the report, and none runs `errdefer`, exactly as an explicit `panic` does (chapter 5).

When wraparound is what you actually mean, say so with the wrapping operators `+%`, `-%`, and `*%`:

```va
fn main(): i32 {
    var x: i32 = 2147483647
    x = x +% 1
    if x < 0 { return 42 }
    return 1
}
```

This program exits with code 42: the addition wraps to the most negative `i32`, deliberately and visibly. Checksums, hashes, and counters that are defined modulo 2^32 belong in this form; everything else gets the checked operators and the panic that finds the bug.

## What `unsafe` does and does not do

`unsafe { ... }` is a block, not a mode. Inside it, a short list of operations becomes permitted:

- Dereferencing raw pointers, `*p` and `*p = v`.
- Reading and writing mutable module globals.
- Building an allocator from raw parts and dispatching through it
  (`mem.allocator_from_raw`, `mem.allocator_raw_alloc` and siblings),
  building a stream the same way (`io.reader_from_raw`,
  `io.writer_from_raw`), the raw byte helpers other than
  `mem.alloc_bytes`, and the uninitialized allocation forms.
- Invalidating storage that aliases may still point into:
  `mem.free_slice`, `mem.destroy`, `mem.free_str`, a successful
  `mem.resize_slice`, `mem.remap_slice`, or `mem.grow_slice` (and
  their `_init` forms), and `reset()` and `deinit()` on allocator
  owners and containers. Closing a file, waiting on a child, and
  signalling a child are not on this list: those handles have
  private descriptor and pid fields and must-consume checking, so
  `file.close()`, `process.wait(bd, child)`, and
  `child.kill(signal)` are safe code.
- Forging views from raw parts: `mem.slice_from_ptr`,
  `mem.ptr_from_slice`, `mem.str_from_bytes_unchecked`, and the
  unchecked byte reinterpretations.
- Calling foreign functions and the other systems operations covered in [Systems and FFI](13-systems-and-ffi.md).

Everything else keeps its checks. Overflow still panics inside `unsafe`, bounds are still checked inside `unsafe`, and escape analysis still rejects dangling frame views inside `unsafe`, as the global-stash fragment earlier showed. This fragment panics with `integer overflow`, exactly as it would without the block:

```va-fragment
fn main(): i32 {
    var x: i32 = 2147483647
    unsafe { x = x + 1 }
    return x
}
```

So `unsafe` does not mean "the compiler looks away". It means "this specific operation needs a fact the compiler cannot prove, and the programmer is asserting it". Keep blocks as small as the operation allows, and put the asserted fact in a comment next to it:

```va-fragment
// p came from the caller, who guarantees it points at a live i32
// for the duration of this call.
const value = unsafe { *p }
```

A codebase can be audited by grepping for `unsafe`, and each hit should answer one question in its comment: why is this sound? If the answer needs a paragraph, the block is probably too big or the design is hiding a slice, an optional, or a parameter that would make it safe. The intrinsics that bypass individual checks, such as unchecked indexing, are listed in [Appendix B: Intrinsics](appendix-b-intrinsics.md) and carry the same comment obligation.

Here is the exact guarantee. Compiler-checked operations (bounds, slicing, checked arithmetic, division, copy lengths, frame escape) panic instead of invoking undefined behavior. Manual allocator ownership is a contract, not a proof: double free, use after free, freeing or resizing with a mismatched allocator, length, or alignment, using a slice after a successful resize or remap, reading uninitialized memory obtained through `unsafe`, and forged views can corrupt memory or crash, because the compiler does not track heap ownership. Safe VA code can still double free and use freed memory: resetting a fixed buffer or arena inside `unsafe` while a list still views its storage, then reading through that view in ordinary code, is use-after-free. The language's answer is structure (explicit allocators, arenas that free in bulk, teardown in reverse declaration order) rather than proof. The `mem.heap.debug` allocator detects some of these mistakes during development (double free, foreign free, mismatched length or alignment, canary corruption, leaks), and detection is not prevention. Frame memory, by contrast, is fully checked today, which is one more reason to prefer it.

## Declaring a must-consume type

Some values own a resource that must be released exactly once: a file, a child process, a join handle, an owning container. VA calls these must-consume handles, and they are checked on every exit path (chapters 11 and 12). The owning containers declare it the same way this section teaches: `List(T)`, `Map(K, V)`, and `String` carry `#[must_consume(using = [deinit])]`, and `Bytes`, an alias for `List(u8)`, inherits it. The allocator owners declare it too: `mem.heap.Gpa`, `mem.heap.Fixed`, `mem.heap.Arena`, `mem.heap.DebugAllocator`, and `testing.FailingAllocator` each carry `#[must_consume(using = [deinit])]`, on top of the move and pinning rules above. A type declares its own finishing methods with an attribute on the struct, the enum, or the type function returning one:

```va
#[must_consume(using = [close, detach])]
struct Conn {
    fd: i32
}

fn Conn.close(self: Conn): void {
}

fn Conn.detach(self: *Conn): i32 {
    return self.fd
}

fn main(): i32 {
    var conn = Conn { fd: 42 }
    return conn.detach()
}
```

This program exits with code 42. The `using` list names the only methods that finish a `Conn`. A finisher takes `self: Conn` or `self: *Conn`, or is a function in the same module taking the value as its `self` parameter, which is how `process.wait(bd, child)` finishes a `process.Child`. The compiler validates the declaration itself: a listed name that does not exist, is a field, is a free function without a receiver, belongs to another type, has the wrong receiver, or only exists for one specialization of a generic type is an error at the attribute, naming that name (E0520 to E0523, chapter 15). An empty list, a duplicate name, and `#[must_consume]` without `using` are errors too. The attribute cannot go on a type alias: an alias is another name for the original type, so declare it where that type is defined.

Enforcement is active for user-declared types, the same as for standard library handles. Forgetting a `Conn`, finishing it twice, using it after finishing, discarding it with `_ =`, or overwriting a binding or field that still holds one is a compile error on every exit path, including `return`, `?` propagation, and falling off the end. The forgotten-value error lists the declared finisher signatures. Copying a `Conn` is a move, and the obligation follows it into structs, tuples, optionals, unions, error unions, and enum payloads, including a generic instantiation such as `Box(Conn)` whose fields contain one. An explicitly annotated generic type carries its own obligation at every instantiation.

Only the listed finishers discharge the obligation. An unlisted method defined with the type borrows it: the caller still owes a finisher afterwards, and the defining module is trusted not to drop, duplicate, or stash the value. Passing a `Conn` to a function outside its defining module transfers the obligation, and dropping it inside that function is the same forgotten-value error, so there is no way to launder a handle through a helper. A finisher may hand ownership back through its return type: a listed method returning `Conn`, another must-consume type, a tuple of handles, or an error union carrying one moves the obligation to the result. Finishing a wrapper never implicitly discharges nested must-consume fields: the compiler checks the field obligations inside the finisher, so a `Pool` holding a `Conn` must finish or transfer that `Conn` in `Pool.close`. `mem.zeroed(Conn)` is rejected, because all-zero bytes are not an acquired handle.

Borrowing through a field is still borrowing. A borrow method called on a field place, such as `self.bytes.len()` inside a wrapper over a must-consume field, creates no new obligation: the wrapper still owes its finisher, and the field is still there to finish. Moving a field out with `var x = holder.field` transfers that field obligation to `x`, sibling fields stay available to finish where they are, and finishing or borrowing the whole wrapper afterwards is an error, because that would finish or duplicate the field that already left. Replacing a field is allowed only after the old value was moved out or finished; the replacement then carries a fresh obligation.

```va
#[must_consume(using = [close])]
struct Box {
    v: i32
}

fn Box.get(self: Box): i32 {
    return self.v
}

fn Box.close(self: Box): void {
}

#[must_consume(using = [deinit])]
struct Holder {
    b: Box
}

fn Holder.peek(self: Holder): i32 {
    return self.b.get()
}

fn Holder.deinit(self: *Holder): void {
    self.b.close()
}

fn main(): i32 {
    var holder = Holder { b: Box { v: 7 } }
    const n = holder.peek()
    holder.deinit()
    return n
}
```

This program exits with code 7.

A generic wrapper over a value of unknown type declares the same
obligation, and its finisher drops the wrapped value with
`@drop_value(T, value)` inside `unsafe` (Appendix B). The drop is
resolved when the wrapper is specialized, at compile time, with no
runtime finisher dispatch: when `T` is a must-consume type, the
specialized finisher finishes the value exactly once through its
receiver-only finisher, recursively; when `T` is plain data, the
drop does nothing and the wrapper behaves as before. A generic
helper over the wrapper specializes the same way at its call sites,
so the finisher is only ever generated for a concrete `T`. Writing
`_ = self.value` instead is not a finisher: at a specialization
where the value is must-consume, it is the forgotten-value error
naming `value`. This is a wrapper pattern, not an allocator: the
`mem.heap.Arena` allocator above still reclaims storage with
`reset()` and `deinit()`, and containers built on it still owe
their own `deinit()` first (chapter 11).

```va
const collections = @import("collections")
const mem = @import("mem")

#[must_consume(using = [deinit])]
fn Arena(T: type): type {
    return struct { pub value: T }
}

fn Arena(T: type).deinit(self: Arena(T)): void {
    unsafe { @drop_value(T, self.value) }
}

fn finish_arena(T: type, a: Arena(T)): void {
    var local = a
    local.deinit()
}

fn main(): i32 {
    var xs: collections.List(i32) = collections.List(i32).init(mem.heap.page())
    _ = xs.push(42)
    var held: Arena(collections.List(i32)) = { value: xs }
    held.deinit()
    const plain: Arena(i32) = { value: 42 }
    finish_arena(i32, plain)
    return 42
}
```

This program exits with code 42. Safe VA code can still double
free and use freed memory through a wrong `unsafe` assertion, and
`@drop_value` is one of those assertions: it states that the value
is uniquely owned and not yet finished, so dropping the same value
twice, or dropping a value another owner will also finish, is
undefined behavior at that site.

## Common mistakes

- **Returning a view of a local.** The E0510 diagnostic is not being difficult; the memory really does go away. Return a copy, fill a caller-provided buffer, or allocate.
- **Expecting a slice assignment to copy.** Slices and strings are views. `var view = a[0..2]` aliases `a`; only arrays and structs copy their contents.
- **Expecting a closure to mutate its captures.** Captures are copies. Mutate through a pointer or slice parameter when sharing is intended.
- **Reaching for a global to avoid a parameter.** The `unsafe` tax on every access is the language telling you the dependency belongs in the signature.
- **Wrapping an `unsafe` block around a whole function.** It permits nothing extra beyond the listed operations, and it destroys the audit value. Shrink it to the dereference or the global access.
- **Assuming `unsafe` disables checks.** Overflow, bounds, and escape analysis all still apply. If you want wrapping arithmetic, write `+%`; if you want unchecked indexing, use the named intrinsic and comment why.
- **Sharing a single-threaded allocator across threads.** `mem.heap.fixed` and `mem.heap.arena` have no locking; sharing one across threads without synchronization of your own is a data race. `mem.heap.page` and `mem.heap.gpa` are the thread-safe pair, and `mem.ThreadSafeAllocator` is how that class is carried in a type.
- **Using the old slice after a successful resize or remap.** The returned slice replaces it; the old value may point at moved or released memory. After a failed resize or remap, the original is still valid.
- **Copying between different lengths.** `mem.copy` panics on unequal lengths in every mode. Slice the longer side down first.
- **Zeroing a type whose zero bytes are not a value.** Pointers, function values, and enums with no zero variant are rejected at compile time. Use an `_init` form with an explicit value.

## Summary

- Memory is explicit: no garbage collector, no hidden allocator, no reference counting. Locals live in a per-call frame region that is reclaimed whole on return.
- Arrays and structs copy by value. Slices `[]T` and strings `str` are pointer-plus-length views that alias their backing memory.
- Passing views downward into a call is always fine. Letting a view of frame memory escape, by return, by store, or inside a closure, is a compile error (E0510). The fixes are returning a copy, writing into caller-provided memory, or allocating.
- Allocators are explicit `mem.Allocator` values passed by value, with private vtable fields; raw construction and dispatch require `unsafe`, and safe code uses the initializing `mem` helpers. Allocator owner state (`Fixed`, `Arena`, `Gpa`, `DebugAllocator`, `FailingAllocator`) is private too, reached through receiver methods; plain data such as `mem.heap.GpaStats` and `mem.heap.DebugConfig` keeps public fields. Allocation failure is `mem.AllocError`, an error value. `mem.heap` provides fixed, growing arena, page, general-purpose, and debug allocators, and the collections in chapter 11 grow through whichever one you pass. Container growth quarantines the replaced buffer until `unsafe { xs.deinit() }`, so an older view stays valid with stale contents; invalidation itself always requires `unsafe`.
- `resize_slice` and `remap_slice` return `?[]T`: after success the old slice is dead, after failure the original is still valid. Empty allocations are dangling, never null. Overflow is `OutOfMemory`. `mem.copy` needs equal lengths and panics otherwise in every mode.
- Closures capture copies and are passed downward. `fn[alloc]` is the intended escaping form and is not yet implemented.
- `&x` is safe; `*p` needs `unsafe`. `*T` cannot be offset and is never null in safe code; absence is `?*T`.
- Mutable globals need `unsafe` for every read and write.
- Overflow, bounds, division by zero, and null unwraps panic in safe and `unsafe` code alike. Wrapping arithmetic is spelled `+%`, `-%`, `*%`.
- `unsafe` permits a short list of operations and turns off nothing else. Keep blocks small and comment why each is sound.

Next, [Type functions and comptime](09-type-functions-and-comptime.md) covers computing types and values at compile time, which is how the generic collections over an allocator in chapter 11 are built. Sharing memory between threads is in [Concurrency](12-concurrency.md), and talking to the operating system and C libraries is in [Systems and FFI](13-systems-and-ffi.md).

## Exercises

1. Write `fn sum(xs: []i32): i32` and call it with a whole array and with a sub-range of the same array. Then try to return the sub-range from a helper function and read the diagnostic; fix it two different ways, once by returning a copy and once with a caller-provided buffer.
2. Write a `fill` variant that fills a `[]i32` with the squares of `0, 1, 2, ...` and returns how many elements it wrote as a `usize`. What should it do when the buffer is smaller than the caller hoped? Decide, and make the signature say it.
3. Take the closure counter example and rewrite it so the count really persists between calls, first with a pointer parameter and then with a struct holding the count. Which version would you rather review?
4. Find every `unsafe` block in the examples of this chapter and write the one-line soundness comment each would need in real code. For the mutable global, rewrite the program to pass the state as a parameter instead, and compare.
