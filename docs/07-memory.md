# 07 — Memory

**Status:** Working draft. Nothing here is ratified.

## Scope

Where memory comes from, who owns it, and what the compiler guarantees about
it. This is the document that decides whether VA is a systems language or
merely a compiled one.

## Model

### D-MEM-1 — Manual memory, no GC, no borrow checker

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Memory is managed by the programmer through explicit
allocators. There is no garbage collector, no reference counting inserted by the
compiler, and no lifetime checking. Use-after-free, double-free, and leaks are
possible; the language's answer is structure (allocators, `defer`, bounds
checks, no pointer arithmetic on `*T`) rather than proof. Escape analysis and
compiler analysis for catching double frees and dangling pointers are deferred
to post-v0 (user note: these are desired but not in scope for 1.0).

**Exact guarantee (decision 0081, 2026-12-29).** Compiler-checked operations (bounds, slicing, checked arithmetic, division, copy lengths, frame escape) panic instead of invoking undefined behavior. Manual allocator ownership is a contract, not a proof: double free, use after free, freeing or resizing with a mismatched allocator, length, or alignment, using a slice after a successful resize or remap, reading uninitialized memory obtained through `unsafe`, and forged views can corrupt memory or crash, because the compiler does not track heap ownership. The `mem.heap.debug` allocator detects some of these mistakes during development; it does not prevent them or prove a program correct. VA does not
claim zero undefined behavior for safe code while heap ownership is manual
and untracked.

**Why.** Both a GC and a borrow checker are whole-language commitments: a GC
requires a runtime and changes the meaning of every pointer; a borrow checker
changes what programs are legal. Neither is on the table for a language that
wants C interop as a first-class feature.

**Alternatives.** Region inference (Cyclone), ownership without borrow checking
(Vale), reference counting by default (Swift). All are interesting; none is in
scope for 1.0.

### D-MEM-2 — Allocators are explicit

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20; amended 2026-12-21 to align with D-MEM-10; amended 2026-12-29 by decision 0081).** An allocator is a value with a context pointer and a four-slot vtable:

```
struct Allocator {
    ctx: *u8
    alloc: fn(ctx: *u8, len: usize, align: usize): ([*]u8 | AllocError)
    resize: fn(ctx: *u8, buf: [*]u8, old: usize, new: usize, align: usize): bool
    remap: fn(ctx: *u8, buf: [*]u8, old: usize, new: usize, align: usize): ?[*]u8
    free: fn(ctx: *u8, buf: [*]u8, len: usize, align: usize): void
}
```

`resize` grows or shrinks in place and reports success. `remap` may move
the block and returns the new pointer, or null, in which case the original
block is still valid. After a successful resize or remap the old slice or
pointer must not be used again. Calling a vtable field directly requires
`unsafe`, because the raw vtable hands out uninitialized memory; safe code
uses the `mem` helpers, which initialize. Empty allocations are dangling,
never null, and are never passed to the free or remap slots. Alignment
must be a power of two. Size computations in the helpers are checked, and
overflow is `AllocError.OutOfMemory`. Ownership is manual: whoever holds
an allocation frees it with the same allocator, length, and alignment, or
hands that duty to someone else explicitly. Each allocator declares
whether it is single-threaded or thread-safe; `mem.heap.fixed` and
`mem.heap.arena` are single-threaded, and their state must outlive every
allocation and every `Allocator` copy derived from them.

Functions that allocate take an `Allocator` parameter explicitly:

```
fn parse(alloc: Allocator, src: str): Ast | error
```

**Why.** An explicit parameter means the allocation site and the allocator are
both visible in the signature, and no function allocates without saying so.
This is the single biggest difference from languages with a global mem.heap.

**Alternatives.** An implicit context allocator (Odin's `context.allocator`).
Rejected as the default because it hides the dependency; it may be offered as
an opt-in convenience in the standard library.

**Resolved 2026-12-29 (decision 0081).** No default allocator parameters:
the signature is the documentation.

### D-MEM-3 — Stack and heap

**Rejected.** Locals live on the stack. Heap memory comes only from an
allocator call. The compiler never allocates on the heap implicitly, with one
documented exception: an escaping closure allocates its environment.

**Why.** "No hidden allocations" is only credible if it is absolute. Closures
are the one place where the alternative is to forbid a useful feature.

**Open sub-questions.** Does a large local (`[1 << 20]u8`) get a stack-overflow
warning? (Proposal: a lint, not an error.)

### D-MEM-4 — Deallocation

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `defer alloc.free(buf);` is the idiom. There are no destructors
in v0; `defer` is the cleanup mechanism, and it composes with error returns
because it runs on every exit path.

**Why.** Destructors require a rule for when they run, in what order, and what
happens if they fail — three hard questions that `defer` answers trivially.

**Open sub-questions.** Do user structs get a `deinit` convention (a method,
not a language feature) that `std` containers follow? (Proposal: yes, by
convention, and the linter can check that a struct holding an allocator has
one.)

### D-MEM-5 — Pointer rules

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).**

- `*T` cannot be offset. `[*]T` can.
- Nullability only through `?*T`.
- No aliasing rules are enforced. Two mutable pointers to the same memory are
  legal.
- Dangling pointers are undefined behavior when dereferenced, and the language
  does not pretend otherwise.

**Why.** Aliasing rules without a checker are documentation, not safety. Being
explicit that they are not enforced is more honest than a half-enforced model.

### D-MEM-6 — Layout control

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `#[align(n)]` on fields and types, `#[packed]` on types,
`#[c]` on types for the platform C layout, and the intrinsics `@size_of(T)`,
`@align_of(T)`, `@offset_of(T, field)`.

**Why.** A systems language that cannot describe a hardware register block or
a network packet cannot replace C. These attributes are the minimum.

**Open sub-questions.** Does `#[packed]` allow unaligned loads through normal
pointers, or does it require `@unaligned_load(ptr)`/`@unaligned_store(ptr, value)`
accessors? (Proposal: it requires explicit unaligned accessors, because unaligned loads are UB on some targets.)

## Allocation strategy in the standard library

### D-MEM-7 — Allocators shipped in v0

**Accepted (user-ratified 2026-12-21, amended).** `mem.heap` ships four explicit allocators in `v0.1` — `page`, `arena`, `fixed`, and `debug` — all implementing VA's unified four-method `Allocator` interface (`alloc`, `resize`, `remap`, `free`) returning `T | AllocError` where fallible (D-MEM-2, D-MEM-10).

**Stage note (2026-12-29, decisions 0081 and 0083).** Mem stage 2
shipped all five allocators: `fixed`, growing `arena`, `page`,
`debug`, and the general-purpose `gpa` the user approved for stage 2,
superseding the earlier post-v0.1 deferral below. `page` stores its
mapping base in a header before the block (never recomputed from
length and alignment), trims head/tail pages on Linux, and releases
at the exact stored base on Windows. `debug` detects and reports;
it does not prevent. Consumer migration is stage 3, not started. The `heap` package merged into `mem` as the `mem.heap` namespace on 2027-01-01 (shape A): `@import("heap")` is a hard error naming `mem.heap`, there are no flat `mem.gpa()`/`mem.Gpa` aliases, and the name `heap` is free for user packages.

| Allocator | Purpose |
| --- | --- |
| `mem.heap.page` | Direct OS virtual-memory page allocator (one OS request per allocation) for bootstrap, large buffers, and tests |
| `mem.heap.arena` | Explicit bump-allocator wrapper over a backing `Allocator` for dynamic allocations that must outlive a lexical frame (D-MEM-14), including phase-scoped and program-lifetime ("immortal") allocations (D-VIS-5). Individual `free()` calls are no-ops; all memory is reclaimed in bulk via `arena.deinit()` or `arena.reset()` |
| `mem.heap.fixed` | Bump/slice allocator backed by a caller-supplied buffer with zero OS syscalls, for freestanding/embedded targets, scratch buffers, and deterministic tests |
| `mem.heap.debug` | Wrapping allocator for development/testing that detects memory leaks, double-frees, and invalid frees, and applies D-MEM-13 memory poisoning on freed regions |

**Unified `Allocator` vtable (D-MEM-2 / D-MEM-10 / D-MEM-4).** Every `mem.heap` allocator exposes the standard four-operation vtable (`alloc`, `resize`, `remap`, `free`). Fallible allocation operations return `T | AllocError`; resize and remap report failure as `false` and `null` so the original block stays usable.

**Separation from lexical frame regions (D-MEM-14).** Compiler-managed regions (D-MEM-14) are lexical/call frames (hardware stack + escape-checked frame bump-arenas) reclaimed in $O(1)$ on scope exit. `mem.heap` allocators (`page`, `arena`, `fixed`, `debug`) are explicit runtime values used when data must outlive a frame and cannot simply be written into caller-owned memory.

**General-purpose allocator in stage 2.** A multi-size-class general-purpose allocator (`mem.heap.gpa`) was approved for mem stage 2 on 2026-12-29 (decision 0081), superseding the earlier post-v0.1 deferral, and shipped in stage 2 (decision 0083): size classes 16 B to 32 KiB over page chunks, locked, thread-safe.

**Arenas are a first-class strategy, not an afterthought.** The vision
commits to region-based memory for allocations that live until the end of a
phase or of the program (D-VIS-5). Any `Allocator` can be backed by an arena:
an arena hands out bump-allocated memory, and releasing it releases
everything allocated through it in one operation. Containers and queues built
per-request use `arena.allocator()` and need no individual `free`.

**Why.** The four above cover the cases that appear in the first thousand lines
of any program. A general-purpose allocator is a project of its own and should
not block the compiler. Renaming `heap.region` to `heap.arena` (today `mem.heap.arena`) keeps a
strict naming boundary between explicit `mem.heap.arena` allocators and
language-level lexical frame regions (D-MEM-14).

### D-MEM-8 — Allocations are initialized

**Status: Accepted (2026-12-19); amended 2026-12-29 by decision 0081.**

Every allocation returned by a safe `mem` helper is initialized before it
is returned. The raw vtable hands out uninitialized memory and is behind
`unsafe`; the helpers zero or fill at the helper boundary. `alloc_bytes`
zeroes. Typed allocation zeroes only for zero-valid types, whose all-zero
bytes are a valid value, enforced by the compiler and exposed as
`@is_zero_valid(T)`; other types use the `_init` forms with an explicit
value. Grown space from resize, remap, and grow is zeroed or filled the
same way. Uninitialized forms exist only behind `unsafe`
(`alloc_bytes_uninit`, `alloc_slice_uninit`, `create_uninit`), and reading
that memory before initializing it is a contract violation. There is no
`@undefined()` marker. If a value is not ready, use an optional initialized
to `null` and assign it later.

**Why.** Uninitialized memory is UB and a security bug. Paying for zeroing at
the allocation boundary keeps every allocation in a defined state and removes
an entire UB category; the cost is explicit at the allocation call rather than
hidden in a poison pattern.

**Alternatives.** Returning uninitialized memory and requiring explicit
`std.mem.zero` (earlier proposal) was rejected: every allocation became a
potential uninitialized read. The unsafe raw-allocation API that exists is
not reachable from safe code: the compiler gates the vtable fields and the
uninitialized helpers behind `unsafe`.

## Open questions

- **Q-MEM-1** (Closed 2026-12-20 by D-MEM-9) Is there any form of ownership annotation (a `move` keyword, a
  `unique` pointer) to catch double frees without a full borrow checker?
- **Q-MEM-2** (Closed 2026-12-20 by D-MEM-10) Are allocators allowed to fail, and is failure `T | AllocError` or `?T`?
  (Proposal: `?`, because out-of-memory is not an error tag the caller can
  usually do anything about.)
- **Q-MEM-3** (Closed 2026-12-20 by D-MEM-11) Does `defer` run before or after
  the return value is evaluated? After — the return expression is evaluated
  into the return slot first, then `defer` runs, then control returns to the
  caller.
- **Q-MEM-4** (Closed 2026-12-20 by D-MEM-12) Is there a `no_std` mode with no
  allocator at all, for freestanding targets? Yes — freestanding core is split
  from `std`, with explicit allocator passing and zero heap dependency.
- **Q-MEM-5** (Closed 2026-12-20 by D-MEM-13) How do slices of a freed buffer behave in debug builds — poison,
  or trap? (Proposal: the debug allocator poisons on free.)
- **Q-MEM-6** (Closed 2026-12-20 by D-MEM-14; final 2026-12-21) Are regions tied to a lexical scope (compiler-managed, freed
  automatically at scope exit) or explicit objects freed with
  `defer region.deinit()`? Compiler-managed lexical/call-frame regions:
  fixed locals on the hardware stack, dynamically sized frame-local allocations
  in escape-checked frame bump-arenas, reclaimed in $O(1)$ on scope/call exit
  with no destructors. Escaping data uses caller-provided memory or an explicit
  allocator (D-MEM-7).

## Cross-references

- `defer`: [04 Control flow](04-control-flow.md).
- Bounds checks and UB policy: [16 Safety](16-safety.md).
- C layout and FFI: [11 Systems access](11-systems-access.md).
- Allocator-aware containers: [09 Standard library](09-standard-library.md).
- How allocations are lowered: [12 Compilation](12-compilation.md).
