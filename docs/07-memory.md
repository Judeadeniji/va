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

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** An allocator is a value with a vtable:

```
struct Allocator {
    alloc: fn(self: *Allocator, len: usize, align: usize): ?[*]u8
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
(`alloc: Allocator = std.heap.page`)? (Proposal: no defaults, because the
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

| Allocator | Purpose |
| --- | --- |
| `std.heap.page` | OS-backed, one allocation per request, for bootstrap and tests |
| `std.heap.region` | bump allocator over a region; everything allocated from it is freed at once. **First-class** strategy for phase- and program-lifetime ("immortal") allocations, keeping the footprint lean (D-VIS-5) |
| `std.heap.fixed` | fixed buffer, no system calls, for embedded and tests |
| `std.heap.debug` | wraps another allocator, tracks leaks and double frees, slow |

**Note:** All allocators share a unified `Allocator` interface with a single `alloc` method; `std.heap.region` is the first-class strategy for immortal allocations. A general-purpose allocator is planned but not required for v0.1.

A general-purpose allocator (free lists, size classes) is planned but not
required for v0.1.

**Regions are a first-class strategy, not an afterthought.** The vision
commits to region-based memory for allocations that live until the end of a
phase or of the program (D-VIS-5). Any `Allocator` can be backed by a region:
a region hands out bump-allocated memory, and releasing the region releases
everything allocated through it in one operation. Containers and queues built
per-request use `region.allocator()` and need no individual `free`.

**Why.** The four above cover the cases that appear in the first thousand lines
of any program. A general allocator is a project of its own and should not block
the compiler.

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
- **Q-MEM-3** Does `defer` run before or after the return value is evaluated?
  (Proposal: after, so the deferred code can read the result.)
- **Q-MEM-4** Is there a `no_std` mode with no allocator at all, for
  freestanding targets?
- **Q-MEM-5** (Closed 2026-12-20 by D-MEM-13) How do slices of a freed buffer behave in debug builds — poison,
  or trap? (Proposal: the debug allocator poisons on free.)
- **Q-MEM-6** (Closed 2026-12-20 by D-MEM-14) Are regions tied to a lexical scope (compiler-managed, freed
  automatically at scope exit) or explicit objects freed with
  `defer region.deinit()`? (Proposal: explicit object in v0, because it keeps
  ownership visible; lexical sugar can come later.)

## Cross-references

- `defer`: [04 Control flow](04-control-flow.md).
- Bounds checks and UB policy: [16 Safety](16-safety.md).
- C layout and FFI: [11 Systems access](11-systems-access.md).
- Allocator-aware containers: [09 Standard library](09-standard-library.md).
- How allocations are lowered: [12 Compilation](12-compilation.md).
