# 16 — Safety

**Status:** Working draft. Nothing here is ratified.

## Scope

What the compiler guarantees for code that does not opt out, what it checks at
runtime, and what is explicitly undefined. The goal is a precise boundary.

**Exact guarantee (decision 0081, 2026-12-29).** Compiler-checked operations (bounds, slicing, checked arithmetic, division, copy lengths, frame escape) panic instead of invoking undefined behavior. Manual allocator ownership is a contract, not a proof: double free, use after free, freeing or resizing with a mismatched allocator, length, or alignment, using a slice after a successful resize or remap, reading uninitialized memory obtained through `unsafe`, and forged views can corrupt memory or crash, because the compiler does not track heap ownership. A debug allocator (planned) detects some of these mistakes during development; it does not prevent them or prove a program correct.

## Checks

### D-SAF-1 — Bounds checks

**Accepted (amended 2026-12-21; user-ratified 2026-12-21; originally accepted 2026-12-20).** Slice and array indexing is bounds-checked in `debug`, `release-safe`, and `release-small` modes, and retained in `release-fast` as a soundness-critical check (D-SAF-10, D-SAF-12). Checks may be removed only when statically proven redundant by the compiler, or explicitly bypassed via a per-call `unsafe` operation such as `@unchecked_index(s, i)`, which is greppable and documented as undefined behavior when out of range. Slicing (`s[a..b]`) always keeps its checks unless statically proven redundant or explicitly bypassed.

**Why.** Bounds checks are the single highest-value runtime check per instruction spent. Removing them should be a deliberate, per-call `unsafe` decision, not a global build flag, so safe code remains sound in every mode.

**Open sub-questions.** Does the optimizer elide checks it can prove unnecessary? (Proposal: yes, and the debug mode reports how many were elided, so the cost is visible.)

### D-SAF-2 — Integer overflow

**Status: Accepted (2026-12-19).**

In `debug` and `release-safe`, `+ - *` panic on overflow.
Explicit wrapping operators exist (`+%`, `-%`, `*%`) and saturating ones
(`+|`, `-|`, `*|`). In `release-fast`, plain operators wrap.

Division by zero and shift counts ≥ bit width always panic, in every mode,
because the hardware behavior is either a trap or garbage.

**Why.** Silent wraparound is a security bug in parsers, allocators, and
length calculations. Panicking in safe modes turns a memory corruption into a
crash with a line number.

### D-SAF-3 — Undefined behavior policy

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** The list of UB is short, explicit, and in the specification:

- Data races (concurrent writes to same memory location without synchronization)
- Calling a function through a pointer with incompatible type
- Violating the `extern "c"` contract (e.g., foreign unwinding across an extern call)
- Manual allocator contract violations: double free, use after free,
  freeing or resizing with a mismatched allocator, length, or alignment,
  and using a slice after a successful resize or remap (decision 0081)
- Reading uninitialized memory obtained through `unsafe`, and using forged
  views built by unsafe view constructors with wrong pointer, length, or
  validity facts

`unreachable` being reached is **not** UB; it is a checked runtime trap per D-CTL-8. Its panic clause is superseded by D-ERR-13: reaching `unreachable` is an ordinary panic, so it unwinds to the task boundary with `defer` running.

**Amended 2026-12-21: see D-ERR-13.**

Null pointer dereference is prevented by the type system (`*T` is never null; `?*T` must be checked). References to lexical/call-frame memory cannot escape their frame (compile-time escape analysis, D-MEM-14); dangling pointers to explicitly freed heap allocations are not prevented, which is exactly why the guarantee above is stated as checked operations plus a manual ownership contract, not zero UB. Out-of-bounds access is a runtime error through bounds checks, not UB.

**Why.** Minimize UB to the absolute minimum. A precise list is testable. "The compiler may do anything" is a license for optimizer bugs that users cannot diagnose.

**Open sub-questions.** Resolved in direction by D-SAF-12 and D-CMP-3: the guarantee is hard, and LLVM lowering must not introduce UB (explicit checks/traps, no speculative UB flags, no `poison`/`undef`).

### D-SAF-4 — Uninitialized memory

**Status: Rejected (2026-12-19); replaced by D-VAL-5 and D-MEM-8.**

The earlier proposal allowed `@undefined()` storage and treated reading it as
undefined behavior. That is rejected for safe code: every binding and every
allocation returned by a safe `mem` helper is initialized at creation,
either zeroed, filled, or starting as an optional at `null`. Uninitialized
allocation exists only behind `unsafe` (the raw allocator vtable and the
`_uninit` helpers, decision 0081), and reading it before initializing is a
contract violation. "Not initialized yet" in safe code is represented by a
`null` optional and checked as such.

### D-SAF-5 — Null

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** There are no null pointers in safe code. `?*T` is the only way to
express absence, and unwrapping it (`x.?`) panics when absent. Passing a
non-optional pointer to a function guarantees it is non-null.

**Why.** This is the cheapest safety property in the whole document: it costs
one type constructor and removes an entire class of crash.

### D-SAF-6 — The unsafe boundary

**Status: Accepted (2026-12-19); `unsafe` is a block (D-SYS-8).**

`unsafe { ... }` marks a block whose contents are audited as a unit. The
operations that can trigger UB are individually named in D-SAF-3. The
boundary includes raw pointer dereference, mutable globals, foreign calls,
direct allocator vtable field calls, the raw byte helpers
(`resize_bytes`, `remap_bytes`, `free_bytes`), uninitialized allocation
(`alloc_bytes_uninit`, `alloc_slice_uninit`, `create_uninit`), and forged
view constructors (`slice_from_ptr`, `str_from_bytes_unchecked`, the
unchecked byte reinterpretations). Requiring the block does not make
everything inside it allowed: each dangerous operation still has its own
name and checkable rule, and checked operations keep panicking inside the
block. A codebase can be audited by grepping for `unsafe`.

## Debug facilities

### D-SAF-7 — Debug-mode instrumentation

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Debug builds can enable, per flag:

- `--sanitize=address` — address checking via the debug allocator (no
  dependency on ASan).
- `--sanitize=undefined` — extra checks for casts and shifts.
- `--sanitize=leak` — leak report at exit.

**Why.** The debug allocator already tracks allocations; turning that into a
report is cheap and catches the leaks that manual memory management produces.
It detects some contract violations during development; it does not prevent
them or prove a program correct (decision 0081). It is planned for mem
stage 2 and does not exist yet.

**Note.** Sanitizers are opt-in per flag; none are enabled by default.

## Open questions

- **Q-SAF-1** (Closed 2026-12-20 by D-SAF-12) Is the safe-code guarantee a hard promise (soundness) or an
  practical guarantee? If hard, the backend must not introduce UB that the front end
  allows.
- **Q-SAF-2** (Closed 2026-12-20 by D-SAF-8) Are integer conversions checked by default
  (`@int_cast(x)` panics) or is truncation the default?
- **Q-SAF-3** (Closed 2026-12-20 by D-SAF-9) Is there a stack-overflow check (guard page vs explicit depth
  counter)?
- **Q-SAF-4** (Closed 2026-12-20 by D-SAF-10) Does `release-fast` remove all
  checks, or is there a `--no-checks` flag separate from the optimization level?
  `release-fast` strips `debug_assert` and debug instrumentation but retains
  soundness-critical checks; unchecked operations require explicit per-call-site
  `unsafe`, never a global flag.
- **Q-SAF-5** (Closed 2026-12-20 by D-SAF-11) Are there runtime assertions in the standard library that cannot
  be disabled (e.g. invariant checks in Bytes)?

## Cross-references

- Pointer rules and allocators: [07 Memory](07-memory.md).
- The `unsafe` block: [11 Systems access](11-systems-access.md) D-SYS-8.
- Initialization and zero/null rules: [03 Values](03-values-and-bindings.md)
  D-VAL-5, [07 Memory](07-memory.md) D-MEM-8.
- How checks are lowered and elided: [12 Compilation](12-compilation.md).
- Panic behavior: [17 Runtime](17-runtime.md).
