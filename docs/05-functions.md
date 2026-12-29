# 5 — Functions

**Status:** Working draft. Nothing here is ratified.

## Function declarations

### D-FUN-1 — Tuple returns

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Functions support tuple returns via `: (T1, T2, ...)` or `: (T1 | T2)`. Multiple return values are unpacked at call sites with destructuring assignment.

### D-FUN-2 — Value capture only

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Closures capture values by copy; `fn[name]` allocator syntax required when capturing; no `&` capture; no implicit allocation.

### D-FUN-3 — Recursion and TCO

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Recursion is supported. Tail-call optimization (TCO) is not guaranteed; opt-in lint deferred.

### D-FUN-4 — Methods

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Methods use `p.len()` sugar; `self` naming and receiver rules in Q-FUN-6 / D-FUN-6.

### D-FUN-5 — Rest parameters

**Accepted (user-ratified 2026-12-21, amended).** VA functions support homogeneous, TypeScript-style rest parameters (`...args: T`) in v0. Rest arguments are materialized on the **caller's hardware stack** and passed to the callee as a standard read-only slice (`(ptr, len)`), requiring zero heap allocation, zero allocator arguments, and enforcing compile-time frame escape safety (D-MEM-14). C-style untyped variadics remain strictly restricted to `extern` declarations.

**Rules:**
- **Declaration syntax and type (D-TYP-21):** Declared as the final parameter using `...name: T` (at most one rest parameter per function). Homogeneous element type `T` in v0 (consistent with D-TYP-21, no generics in v0). Inside the callee, `name` has read-only slice type (`[]const T`, or immutable `[]T` per VA's slice syntax) with standard D-SAF-12 runtime bounds checks and no artificial upper bound on argument count.
- **Call forms and single-slice spread:** Callable with zero or more positional arguments (`f()`, `f(a)`, `f(a, b, c)`). Forwarding an existing slice via single-argument spread (`f(...xs)`) passes `xs` directly as `(ptr, len)` with zero copy. Mixing positional arguments and spread (`f(a, ...xs)`) or passing multiple spreads (`f(...xs, ...ys)`) is disallowed in v0 so calls never require dynamic concatenation buffers.
- **Allocation and lifetime (D-MEM-14):** At positional call sites `f(e1, ..., eN)`, the caller allocates a temporary `[N]T` array in its own hardware stack frame and passes a slice to it (or passes a zero-length empty slice when `N == 0`). Under D-MEM-14 escape analysis, the rest slice carries the caller's call-frame region depth; the callee cannot return it or store references into it in longer-lived memory.
- **ABI and lowering (D-CMP-3):** Lowers in MIR-to-LLVM identically to a normal slice parameter `(ptr, len)`.
- **`extern` C-variadic separation (`11-systems-access.md`):** Untyped C-style variadic parameters remain allowed *only* on `extern` declarations, require `unsafe` at call sites, and use the target platform's C `va_list` ABI. VA rest parameters never use C varargs.

**Why.** Delivers ergonomic variadic function calls in safe VA with zero heap allocation, zero hidden runtime machinery, trivial `(ptr, len)` ABI lowering, and full static dangling-pointer protection via D-MEM-14.

**Costs.** Disallows heterogeneous rest arguments and mixed positional+spread calls (`f(a, ...xs)`) in v0 to avoid implicit buffer allocation.

### D-FUN-6 — receiver auto-ref/deref

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Single-step auto-ref / auto-deref between `T` and `*T`; no multi-hop deref chains; no implicit dynamic dispatch.

## Returns

Returning a value takes an explicit `return` (D-CTL-5, amended 2026-12-29;
see [decisions/0070](decisions/0070-explicit-return.md)). The last
expression of a function or closure body is not returned automatically.
The return type annotation may be omitted, in which case the compiler
infers it from the explicit `return` expressions only; a function with no
`return` expressions is `void`. Bare `return` works in `void` and
`void | E` functions, and `return void` also works because `void` is a
unit value. Tuple returns (D-FUN-1) are returned the same way, with one
`return` of the tuple value. Value-yielding `if`, `switch`, and block
expressions keep their implicit value, so `return if c { 1 } else { 2 }`
needs no `return` inside the arms.

## Open questions

- **Q-FUN-1** (Deferred) Generic functions — out of scope in v0 per D-TYP-21. Reopens with Q-TYP-1.
  Amended 2026-12-21: see D-TYP-22 (schedule and direction).
- **Q-FUN-2** (Closed 2026-12-20 by D-FUN-7) Is there an `inline` keyword, and does it mean anything beyond a hint? (Proposal: `inline` is a hint, and the optimizer is free to ignore it.)
- **Q-FUN-3** (Closed 2026-12-20 by D-FUN-8) Are there function attributes for calling convention, e.g. `#[naked]`, `#[interrupt]`, `#[cold]`? Which ones are in v0?
- **Q-FUN-4** (Closed 2026-12-20 by D-FUN-9) Can a function be declared before its body is defined, for mutual recursion across modules? (Proposal: no forward declarations; module-level order independence covers it.)
- **Q-FUN-5** (Closed 2026-12-20 by D-FUN-10) Is `self` by value ever allowed, and what does it mean for a struct that is not `Copy`?
- **Q-FUN-6** (Closed 2026-12-20 by D-FUN-6) Receiver rules for the
  `recv.method(args)` sugar:
  - Single-step auto-ref / auto-deref between `T` and `*T`; no multi-hop deref
    chains and no implicit dynamic dispatch.

## Cross-references

- Closures and captures: [03 Values & Bindings](03-values-and-bindings.md).
- Allocator `fn[name]` syntax: [07 Memory](07-memory.md).
- Receiver types: D-FUN-6.