# 11 — Systems access

**Status:** Working draft. Nothing here is ratified.

## Scope

The parts of the language that talk to the machine and to foreign code: FFI,
inline assembly, syscalls, volatile access, raw memory, endianness, and bit
operations. This document decides how much of C's power VA exposes and how
loudly it marks the danger.

## FFI

### D-SYS-1 — C interop

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Attributes use `#[ … ]` bracket syntax (`#[c]`,
`#[link]`), keeping them distinct from intrinsics (which use `@`). C-named
types (c_int, c_long, ...) live in a standard package; usize maps to size_t.
Null-terminated C strings have a distinct pointer type ([*:0]u8). Each extern
declaration carries a stack bound or gets a configured default, and
`#[max_stack]` includes it. Blocking externs are marked at the declaration
(D-CON-1). The no-undefined-behavior guarantee does not extend across the FFI
boundary: the compiler can list all extern declarations and calls. Memory
returned by C is explicit memory, freed by its matching C function; a
c_allocator wrapper is provided.
Variadic parameters are allowed only on extern declarations. Callbacks use
extern "c" function types; a trap inside a callback ends the process.
Unsupported calling conventions are a compile error on that target.

```
extern "c" fn puts(s: [* :0]u8): i32
extern "c" fn malloc(size: usize): ?*anyopaque
extern "c" fn free(p: ?*anyopaque)
```

`extern "c"` declares a foreign function with the C calling convention and no
name mangling. `#[c]` on a struct requests the platform C layout. Calling
conventions beyond `"c"` (`"sysv"`, `"win64"`, `"fastcall"`) are named strings
and validated by the backend. Linking: the manifest wins over `#[link]`. No
build-time command execution, and freestanding builds link nothing by default.

**Why.** C interop is part of "C is a guest, not the host" (D-VIS-6): optional,
declared, and checkable. It has to be a declaration form, not a mode of the
language, so that the boundary is visible in the source and the compiler can
say what crosses it.

### D-SYS-2 — Inline assembly

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Inline assembly is a statement with a template
compile-time string literal and an operand list. Named operands declare
direction (input, output, or both), and clobbers are listed explicitly.

The template syntax is Intel on x86, documented per target; portable assembly
is not a goal.

An asm block is assumed to have side effects and is never removed or
reordered; `pure` is an opt-in. Memory effects are declared with a memory
clobber. Each block carries a stack bound or a configured default, and
`#[max_stack]` includes it. Assembly must not modify the stack pointer or
switch stacks, except in the runtime. The no-undefined-behavior guarantee does
not extend into unsafe or asm: the compiler can list every asm block. A block
for the wrong target architecture is a compile error. File-level assembly is
deferred. When it lands, assembly written against the VA internal calling
convention is tied to an internal ABI version (decision 0094) and must be
revisited when that version bumps, while assembly written against
`extern "c"` follows the platform C ABI.

```asm
asm("nop")
asm("add {0}, {1}", [x, y] : outputs, "memory" : clobbers)
```
### D-SYS-3 — No libc by default; the OS layer is a target layer

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** The rule is "no C standard library or C runtime
by default." Linux uses direct syscalls. macOS, Windows, and other targets
without a stable syscall interface bind to the OS's own system library,
which is part of the platform layer.

memcpy, memset, memmove, memcmp, and any compiler-required helpers are
always provided by the runtime, written in va or assembly, never C, and
exported as weak symbols. Linux time uses the vDSO, falling back to a
syscall. Linux binaries are static by default. Dynamic linking occurs only
when C is linked.

Without libc, the runtime creates threads and sets up thread-local storage
itself. With libc, it uses pthread. errno is captured immediately after
each extern "c" call, before any park point. The platform layer is a
fixed interface: memory pages, threads, futex-style wait/wake, time,
I/O and netpoller, process exit, args/env. Each target implements it.
Freestanding is a target with no platform layer, limited to the core
packages. CI verifies that a no-interop Linux build has no libc dependency.

**Why.** D-VIS-6 says C is optional; making the default path depend on libc
would make that sentence false. Direct syscalls on Linux are stable and give
the standard library control over error reporting (no `errno` global).
Cross-platform from day 1 (D-VIS-8) means the platform layer is an interface
with one implementation per target, not a Linux special case.

**Open sub-question.** Who provides `memcpy`, `memset`, and friends in a
libc-free build? (Resolved: compiler-builtins, always provided by the
runtime, written in va or assembly, never C, exported as weak symbols.)

## Raw access

### D-SYS-4 — Volatile

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Volatile is expressed with intrinsics, not a type
qualifier: `@volatile_load(ptr)`, `@volatile_store(ptr, value)`. There is no
`volatile` keyword.

**Why.** A qualifier infects every type it touches and interacts badly with
generics and with struct layout. Intrinsics keep the property local to the
access, which is where it actually matters.

**Alternatives.** `volatile *T` (C). Rejected for the reasons above; worth
revisiting if the intrinsic form proves noisy in drivers.

### D-SYS-5 — Raw memory

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `std.mem.copy`, `std.mem.set`, `std.mem.zero`,
`@ptr_cast(x)`, `@align_cast(x)`, `@bit_cast(x)`, `@const_cast(x)`,
`@size_of(T)`,
`@align_of(T)`. Unaligned access requires an explicit
`@unaligned_load(ptr)`/`@unaligned_store(ptr, value)` pair or a `#[packed]`
field.

**Why.** A systems language needs to reinterpret bytes. Naming each operation
keeps the reinterpretation visible, and requiring an explicit unaligned form
means unaligned access is never accidental.

### D-SYS-6 — Endianness

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `std.mem.read_int(T, bytes, endian)` and
`std.mem.write_int(T, bytes, endian)`, plus `@byte_swap(x)`. There is no
implicit endian conversion; a target's endianness is available as a
compile-time constant (`builtin.endian`).

**Why.** Endianness bugs come from implicit conversion in serialization code.
Making the direction an argument at every call site is the fix.

### D-SYS-7 — Bit operations

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `@clz(x)`, `@ctz(x)`, `@pop_count(x)`,
`@rotate_left(x, n)`, `@rotate_right(x, n)`, `@byte_swap(x)`, and the
wrapping/saturating arithmetic operators. These are intrinsics so the backend can map them to single instructions.

**Open sub-questions.** Are these intrinsics or `std.math` functions?
(Proposal: intrinsics for the ones with hardware instructions, `std.math`
wrappers for the rest.)

## The unsafe boundary

### D-SYS-8 — `unsafe` is a block

**Status: Accepted (2026-12-19).**

Amended 2026-12-21: intrinsic names normalized to snake_case.

```
unsafe {
    ...
}
```

`unsafe { ... }` marks a block where the compiler's safety guarantees are
suspended. The operations that require it are individually named and listed in
[16 Safety](16-safety.md): raw pointer dereference, inline `asm`, and calling
`extern` functions. Auditing a codebase becomes "grep for `unsafe`".

**Why.** The dangerous operations are still type-checked and must still name
themselves; the block adds one grep-able boundary around them. Making the
boundary a block (rather than a modifier on declarations) keeps it local to the
statements that need it.

**Alternatives.** No `unsafe` block, relying only on the individual names
(`@ptr_cast(x)`, `asm`, `extern` calls). Rejected: a reviewer can find dangerous
code in one grep. A declaration modifier was not adopted because it would
spread the boundary beyond the lines that need it.

**Open sub-questions.** Must the whole body of an `extern "c"` function be
inside `unsafe`, or only calls into one? (Proposal: calls at the use site;
extern declarations themselves are safe to write.)

## Open questions

- **Q-SYS-1** (Closed 2026-12-19) `unsafe` is a block (D-SYS-8).
- **Q-SYS-2** (Closed 2026-12-20 by D-ECO-6) Yes, the exported boundary is the
  platform C ABI (`pub extern "c"`), stable per target platform description.
  A header generator is separate future work.
- **Q-SYS-3** Are C variadic functions callable from VA (`printf`-style), or
  only declarable?
- **Q-SYS-4** (Closed 2026-12-20 by D-ECO-6; amended 2026-12-30 by decision
  [0094](decisions/0094-versioned-internal-abi.md)) The VA internal calling
  convention is a documented, versioned ABI, currently internal ABI
  version 1: compilation units built for the same ABI version and target
  interoperate at the VA-to-VA call boundary, it never changes silently,
  and before 1.0 it changes only with an explicit ABI version bump
  recorded in a decision. It freezes at 1.0. Default layout and std ABI
  are outside this promise and remain not stable across releases.
- **Q-SYS-5** Does `#[c]` layout apply to enums as well as structs?
- **Q-SYS-6** (Closed 2026-12-29 by
  [0073](decisions/0073-simd-plan.md); landed as SIMD v1, recorded in
  [0092](decisions/0093-simd-v1.md)) Fixed-size `vec(T, N)` types
  lowering to LLVM vectors, elementwise operators, shuffle/reduce
  intrinsics, legalized on narrow targets with `builtin.simd_bits`
  reporting the native width. Inline assembly remains available but
  is no longer the only SIMD path.
- **Q-SYS-7** How are C untagged unions represented at the FFI boundary now
  that `union` is not a type keyword (D-SYN-5, Q-TYP-12)? Validated byte
  buffers plus accessor functions, or a dedicated layout form?

## Cross-references

- Layout attributes: [02 Types](02-types.md) and [07 Memory](07-memory.md).
- Bounds checks and UB: [16 Safety](16-safety.md).
- Backend and calling conventions: [12 Compilation](12-compilation.md).
- libc dependency and startup: [17 Runtime](17-runtime.md).
