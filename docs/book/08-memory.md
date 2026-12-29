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
2. Slicing is bounds-checked, like indexing: asking for `a[0..9]` on a three-element array panics with `index out of bounds` rather than producing a view of whatever follows in memory.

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

## Allocators are explicit

When data must outlive the call that creates it, and the caller cannot provide the storage, the memory comes from an allocator: a value the caller passes in. A function that allocates says so in its signature by taking a `mem.Allocator` parameter, so no function allocates behind its caller's back, and tests can substitute an allocator that fails on demand or tracks every byte.

The allocator interface, `mem.Allocator`, is a struct of three function
fields plus a context pointer, the interface-as-value pattern from
[Structs, enums, and methods](06-structs-enums-methods.md): `alloc` hands
out bytes, `resize` tries to grow or shrink a buffer in place, and `free`
releases one. You rarely call the fields directly, because the `mem`
package wraps them in helpers, and the `heap` package provides the
allocators themselves. Both heap allocators are backed by memory you
supply: `heap.fixed(buf)` bumps through a caller-provided buffer and
rewinds it whole with `reset()`, and `heap.arena(backing, capacity)`
bumps through one block taken from another allocator. There is no global
heap and, yet, no page allocator that asks the operating system for
memory. This complete program allocates through a fixed buffer:

```va
const fmt = @import("fmt")
const mem = @import("mem")
const heap = @import("heap")

fn main(): void | error {
    var storage: [256]u8
    var fixed = heap.fixed(storage[0..256])
    var alloc = fixed.allocator()
    var buf = mem.alloc_bytes(&alloc, 16, 8)?
    unsafe { buf[0] = 42 }
    fmt.println("byte {} used {}", [unsafe { buf[0] }, fixed.used()])?
    const grown = alloc.resize(alloc.ctx, buf, 16, 32, 8)
    fmt.println("resize {}", [grown])?
    mem.free_bytes(&alloc, buf, 32, 8)
    fixed.reset()
    fmt.println("used after reset {}", [fixed.used()])?
    return
}
```

```text
byte 42 used 16
resize true
used after reset 0
```

The rules that matter:

- `mem.alloc_bytes(&alloc, len, align)` returns
  `[*]u8 | mem.AllocError`, zeroed. Allocation failure is an ordinary
  error value (see [Errors and optionals](07-errors-and-optionals.md)):
  `OutOfMemory` when the backing storage cannot satisfy the request,
  `InvalidAlignment` when the alignment is not a power of two. Never a
  null pointer, never a panic. Propagate it with `?` or handle it.
- `alloc.resize(alloc.ctx, buf, old, new, align)` is the one operation
  usually called through the field, with the context pointer passed
  explicitly. It returns whether the buffer grew or shrank in place.
- `mem.free_bytes(&alloc, buf, len, align)` releases a buffer. The length
  and alignment are passed back explicitly, so freeing needs no hidden
  bookkeeping in the allocation itself, but the caller must remember what
  it asked for. With a fixed or arena allocator, individual frees do
  nothing and `reset()` is the real reclamation, invalidating everything
  allocated so far at once.
- The `Allocator` value borrows the allocator state it came from.
  Declare the storage first, then the `Fixed` or `Arena`, then the things
  that allocate, and tear down in reverse order.

Most code should not allocate raw bytes. It should pass the allocator to
something that manages storage, above all the collections in
[The standard library](11-standard-library.md): a
`collections.List(i32)` created with `list_init(i32, alloc)` grows
through the allocator and returns its storage with `deinit()`. The
cleanup idiom is explicit: call `deinit()` when the container is done, or
reset the arena or fixed buffer underneath it and reclaim everything at
once. There are no destructors, so an allocator-backed container that is
never deinited holds its storage until the backing allocator is reset.
That is a design choice to make per program, not a leak to discover
later: per-request arenas exist precisely so that nothing inside the
request needs individual cleanup.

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

A `*T` cannot be offset: pointer arithmetic on a single-item pointer is rejected, in `unsafe` too. Pointer-plus-length work belongs in slices, which carry their bounds with them. The many-item pointer `[*]T`, which is what `alloc.alloc` returns, is the raw form for memory whose length the program tracks itself; indexing it is an `unsafe` operation, and getting the length wrong is on you. Prefer `[]T` everywhere a length exists.

Absence is expressed with optionals, as in [Errors and optionals](07-errors-and-optionals.md): a pointer that may not exist is `?*T`, unwrapped with the binding form before use. Safe code has no null pointers to check for, because the type system already asked.

> Status note: at the time of writing, the compiler mistakenly accepts `null` where a plain `*T` is expected, and dereferencing it crashes the program. That is a compiler bug, not a feature: write `?*T` for a possibly-absent pointer and never assign `null` to a `*T`.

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

Safe VA code has no undefined behavior. The runtime checks that back that promise panic with a message and a backtrace, exit code 101, instead of producing a wrong answer quietly:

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

What `unsafe` cannot protect you from is use-after-free and double-free of allocated memory: resetting a fixed buffer or arena while a list still views its storage, or freeing the same buffer twice through an allocator that tracks individual blocks. The language's answer is structure (explicit allocators, arenas that free in bulk, teardown in reverse declaration order) rather than proof, and a debug allocator to catch those mistakes during development is planned but does not exist yet. Frame memory, by contrast, is fully checked today, which is one more reason to prefer it.

## Common mistakes

- **Returning a view of a local.** The E0510 diagnostic is not being difficult; the memory really does go away. Return a copy, fill a caller-provided buffer, or allocate.
- **Expecting a slice assignment to copy.** Slices and strings are views. `var view = a[0..2]` aliases `a`; only arrays and structs copy their contents.
- **Expecting a closure to mutate its captures.** Captures are copies. Mutate through a pointer or slice parameter when sharing is intended.
- **Reaching for a global to avoid a parameter.** The `unsafe` tax on every access is the language telling you the dependency belongs in the signature.
- **Wrapping an `unsafe` block around a whole function.** It permits nothing extra beyond the listed operations, and it destroys the audit value. Shrink it to the dereference or the global access.
- **Assuming `unsafe` disables checks.** Overflow, bounds, and escape analysis all still apply. If you want wrapping arithmetic, write `+%`; if you want unchecked indexing, use the named intrinsic and comment why.
- **Designing around a page allocator that does not exist yet.** `heap.fixed` and `heap.arena` are real, but both are backed by memory you supply. Nothing asks the operating system for memory today, so size your storage deliberately.

## Summary

- Memory is explicit: no garbage collector, no hidden allocator, no reference counting. Locals live in a per-call frame region that is reclaimed whole on return.
- Arrays and structs copy by value. Slices `[]T` and strings `str` are pointer-plus-length views that alias their backing memory.
- Passing views downward into a call is always fine. Letting a view of frame memory escape, by return, by store, or inside a closure, is a compile error (E0510). The fixes are returning a copy, writing into caller-provided memory, or allocating.
- Allocators are explicit `mem.Allocator` values with `alloc`, `resize`, and `free`; allocation failure is `mem.AllocError`, an error value. `heap.fixed` and `heap.arena` provide allocators over memory you supply, and the collections in chapter 11 grow through them. No page allocator exists yet.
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
