# 07 — Memory

**Status:** Working draft. Nothing here is ratified.

## Scope

Where memory comes from, who owns it, and what the compiler guarantees about
it. This is the document that decides whether Nyx is a systems language or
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

**Why.** Both a GC and a borrow checker are whole-language commitments: a GC
requires a runtime and changes the meaning of every pointer; a borrow checker
changes what programs are legal. Neither is on the table for a language that
wants C interop as a first-class feature.

**Alternatives.** Region inference (Cyclone), ownership without borrow checking
(Vale), reference counting by default (Swift). All are interesting; none is in
scope for 1.0.

### D-MEM-2 — Allocators are explicit

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20; amended 2026-12-21 to align with D-MEM-10).** An allocator is a value with a vtable:

```
struct Allocator {
    alloc: fn(self: *Allocator, len: usize, align: usize): ([*]u8 | AllocError)
    resize: fn(self: *Allocator, buf: [*]u8, old: usize, new: usize, align: usize): bool
    free: fn(self: *Allocator, buf: [*]u8, len: usize, align: usize): void
}
```

Functions that allocate take an `Allocator` parameter explicitly:

```
fn parse(alloc: Allocator, src: str): Ast | error
```

**Why.** An explicit parameter means the allocation site and the allocator are
both visible in the signature, and no function allocates without saying so.
This is the single biggest difference from languages with a global heap.

**Alternatives.** An implicit context allocator (Odin's `context.allocator`).
Rejected as the default because it hides the dependency; it may be offered as
an opt-in convenience in the standard library.

**Open sub-questions.** Are there default allocator parameters
(`alloc: Allocator = heap.page`)? (Proposal: no defaults, because the
signature is the documentation.)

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

**Accepted (user-ratified 2026-12-21, amended).** `heap` ships four explicit allocators in `v0.1` — `page`, `arena`, `fixed`, and `debug` — all implementing Nyx's unified three-method `Allocator` interface (`alloc`, `resize`, `free`) returning `T | AllocError` (D-MEM-2, D-MEM-10). A general-purpose allocator (free lists, size classes) is planned post-`v0.1` and does not block the `v0.1` compiler.

| Allocator | Purpose |
| --- | --- |
| `heap.page` | Direct OS virtual-memory page allocator (one OS request per allocation) for bootstrap, large buffers, and tests |
| `heap.arena` | Explicit bump-allocator wrapper over a backing `Allocator` for dynamic allocations that must outlive a lexical frame (D-MEM-14), including phase-scoped and program-lifetime ("immortal") allocations (D-VIS-5). Individual `free()` calls are no-ops; all memory is reclaimed in bulk via `arena.deinit()` or `arena.reset()` |
| `heap.fixed` | Bump/slice allocator backed by a caller-supplied buffer with zero OS syscalls, for freestanding/embedded targets, scratch buffers, and deterministic tests |
| `heap.debug` | Wrapping allocator for development/testing that detects memory leaks, double-frees, and invalid frees, and applies D-MEM-13 memory poisoning on freed regions |

**Unified `Allocator` vtable (D-MEM-2 / D-MEM-10 / D-MEM-4).** Every `heap` allocator exposes the standard three-operation vtable (`alloc`, `resize`, `free`). Fallible allocation operations return `T | AllocError` (never optional `?T`, per D-MEM-10).

**Separation from lexical frame regions (D-MEM-14).** Compiler-managed regions (D-MEM-14) are lexical/call frames (hardware stack + escape-checked frame bump-arenas) reclaimed in $O(1)$ on scope exit. `heap` allocators (`page`, `arena`, `fixed`, `debug`) are explicit runtime values used when data must outlive a frame and cannot simply be written into caller-owned memory.

**General-purpose allocator deferred.** A multi-size-class general-purpose allocator (`heap.gpa`) is planned after `v0.1` and is not required to ship `v0.1`.

**Arenas are a first-class strategy, not an afterthought.** The vision
commits to region-based memory for allocations that live until the end of a
phase or of the program (D-VIS-5). Any `Allocator` can be backed by an arena:
an arena hands out bump-allocated memory, and releasing it releases
everything allocated through it in one operation. Containers and queues built
per-request use `arena.allocator()` and need no individual `free`.

**Why.** The four above cover the cases that appear in the first thousand lines
of any program. A general-purpose allocator is a project of its own and should
not block the compiler. Renaming `heap.region` to `heap.arena` keeps a
strict naming boundary between explicit `heap.arena` allocators and
language-level lexical frame regions (D-MEM-14).

### D-MEM-8 — Allocations are initialized

**Status: Accepted (2026-12-19).**

Every allocation is initialized before it is returned. Raw byte allocations are
zero-filled by the allocator; typed allocations receive the zero/null value of
their type (D-VAL-5). There is no uninitialized allocation path and no
`@undefined()` marker. If a value is not ready, use an optional initialized to
`null` and assign it later.

**Why.** Uninitialized memory is UB and a security bug. Paying for zeroing at
the allocation boundary keeps every allocation in a defined state and removes
an entire UB category; the cost is explicit at the allocation call rather than
hidden in a poison pattern.

**Alternatives.** Returning uninitialized memory and requiring explicit
`std.mem.zero` (earlier proposal) was rejected: every allocation became a
potential uninitialized read. An unsafe raw-allocation API, if ever added, must
not be reachable from safe code.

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
