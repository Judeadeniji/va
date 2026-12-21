# 00 — Vision and overview

**Status:** Foundations locked 2026-12-19. The purpose sentence is accepted
(user-ratified 2026-12-21).

## Foundations (D-VIS-1, accepted 2026-12-19)

| # | Foundation | Notes |
| --- | --- | --- |
| A1 | The project is a programming language named Nyx. | |
| A2 | It is a systems language: native code, explicit memory, C interop available. | The aim is **not** "a better C"; see below. |
| A3 | There is no garbage collector and no borrow checker. | Memory is achieved by structure and checks, not by proof. |
| A4 | The compiler is written in OCaml. | Self-hosting comes later, as the proof that the language is Turing complete (Q-VIS-8). It is not a mandate for building the compiler now. |
| A5 | Cross-platform from day 1. | The language, compiler, and runtime must not bake in Linux or x86-64. Development and the first working target are Linux/x86-64 (D-VIS-8). |
| A6 | v0.1 is a working compiler for a small subset, not a standard library. | See "What v0.1 looks like". |

### What Nyx is for (D-VIS-1)

Nyx is not trying to be a better C. The aim is **as few footguns as possible
and as little ambiguity as possible** — for the person reading the code and for
the automated tools and AI agents that write, inspect, or repair it — backed by
a compiler whose feedback is powerful, precise, and actionable.

That last clause is a design requirement, not marketing. A message that says
"type mismatch" is a failure. A message that points at the span, names both
types, and shows the conversion is the product.

## Purpose

**Accepted (user-ratified 2026-12-21).** Nyx is a self-sufficient systems language: from bare metal to large, well-structured programs, in one language.

The wording was chosen by the user.

Earlier drafts, kept for comparison:

> Nyx is a compiled, cross-platform systems language built to remove footguns
> and ambiguity — for people and for the AI agents that write code in it —
> with a compiler whose feedback tells you exactly what went wrong and how to
> fix it.

> Nyx is a compiled systems language for people who want C's control and
> predictability without C's silence about mistakes.

## Pillars (D-VIS-2, accepted 2026-12-19)

Ordered. When two pillars conflict, the higher one wins.

1. **Predictable cost.** No hidden allocations, no hidden copies, no hidden
   control flow. If a line of code is expensive, that is visible at the call
   site.
2. **No hidden control flow.** No exceptions, no destructors, no operator
   overloading, no implicit conversions, no user-defined coercion. A line of
   code does what it says and nothing else; cleanup is written with `defer`.
3. **Explicit memory.** Allocation is a visible act with a visible allocator.
   Nothing is freed behind your back. Region-based allocation is available for
   lifetimes that end together, so a program can free a whole phase's memory at
   once and keep its footprint lean (D-VIS-5).
4. **The compiler as a teacher.** Error messages are part of the language's
   user interface, budgeted for and tested like any other feature. Every
   message points at a span, says what was expected, and offers a fix where one
   exists. Machine-readable diagnostics are first-class, so editors, CI, and AI
   agents get the same feedback a human does.
5. **Small, boring toolchain.** One binary that builds, runs, tests, formats,
   and documents. No plugin ecosystem required to compile hello world.
6. **C is a guest, not the host.** C interop is a declared boundary with
   defined rules. The language, its runtime, and its standard library must work
   without C: no C syntax legacy, no implicit conversions, no dependency on
   libc. Calling C is possible and honest; it is not the foundation (D-VIS-6).

**Proposed Pillar 2 amendment (2026-12-21, not yet Accepted; see
[D-ERR-13](decisions/0062-D-ERR-13-panics-unwind-to-task-boundary.md) and
[D-CTL-9](decisions/0063-D-CTL-9-flow-analysis.md)):**
Do not change D-VIS-2 until this amendment is ratified.

> Panic is the one non-local exit. There are exactly two exceptions to "no
> hidden control flow":
>
> (a) A panic unwinds only to the task boundary and is observed only at `join`
> and at `thread.scope` exit.
>
> (b) When a task unwinds while holding an unconsumed `JoinHandle(T)`, the
> runtime implicitly joins that child before continuing to unwind. This join
> blocks the unwind.
>
> Nothing else is an exception.

## Non-goals for 1.0 (D-VIS-3, accepted 2026-12-19)

Stating these prevents scope drift:

- No garbage collector.
- No borrow checker or lifetime inference.
- No class inheritance. Interfaces are unified with structs and records, not a
  parallel hierarchy (D-VIS-7).
- No exception handling as a control-flow mechanism. Errors are values.
- No macros in the Lisp sense. Compile-time evaluation covers the use cases.
- No self-hosting requirement for the initial compiler. Self-hosting is a
  later milestone, mostly a proof of Turing completeness.
- No package registry monoculture. A registry is a service, not a language
  feature.
- No C legacy: no C syntax carried over for familiarity, no implicit
  conversions, no required C runtime.

## Audience (D-VIS-4, accepted 2026-12-19)

- Systems programmers leaving C or C++ for something with better defaults and
  fewer ways to hurt themselves.
- People writing tools, emulators, servers, and small runtimes.
- Automated tools and AI agents that generate, read, or repair Nyx code:
  diagnostics and errors are written to be machine-readable as well as
  human-readable.
- Not: beginners learning to program, application developers who want a
  framework, or anyone who needs a GC.

## Memory model at a glance (D-VIS-5, accepted 2026-12-19)

- Allocators are explicit: the caller passes the allocator; nothing allocates
  behind the programmer's back.
- Region-based allocation is first-class: a region owns allocations that share
  a lifetime and frees them all at once. It is the tool for "immortal"
  allocations that live until the end of a phase or the program, and it keeps
  the memory footprint lean without tracking every object individually.
- Details, allocator interfaces, and open questions live in
  [07 Memory](07-memory.md).

## Targets (D-VIS-8, accepted 2026-12-19)

- Cross-platform from day 1: the language, the compiler's front end, and the
  runtime are designed without a built-in assumption about OS, architecture, or
  word size. Target-specific knowledge lives behind a target description.
- Development happens on Linux, and Linux/x86-64 is the first target that must
  actually work. That is a build environment fact, not a limit on the design.
- The exact 1.0 target list is not frozen; see
  [12 Compilation](12-compilation.md) and [17 Runtime](17-runtime.md).

## Delivery model (D-VIS-9, accepted 2026-12-19)

Compile-only for now. `nyx run` compiles and then runs the binary; it does not
interpret. An interpreter mode is planned as a later, separate tool.

## Stability (D-VIS-10, accepted 2026-12-19)

No source-compatibility promise before 1.0: every 0.x release may break source.
After 1.0, semantic versioning with editions for breaking changes; the full
policy is in [18 Specification and ecosystem](18-specification-and-ecosystem.md).

## What v0.1 looks like

A single-file program that compiles and runs:

```
fn main(): void {
    const greeting = "hello"
    var total: i32 = 0
    for i in 0..10 {
        total += i
    }
    fmt.println("{greeting}, total = {total}")
}
```

That program requires: lexer, parser, name resolution, type checking of
integers and strings, `for` over a range, mutation, string formatting, and a
code generator. Everything else in these documents can wait.

v0.1 is done when:

- [ ] It compiles the program above to a native binary on Linux/x86-64.
- [ ] Type errors point at the right span and say what was expected.
- [ ] `nyx fmt` is idempotent on the standard library of examples.
- [ ] The test suite runs in CI on one target.
- [ ] No part of the compiler or that binary assumes Linux/x86-64 outside the
      target description.

## Lineage

Stated so that the borrowings are deliberate rather than accidental:

- **TypeScript:** declaration syntax (`name: Type`), `fn` signatures with
  `: Return`, records, optional fields, union types written with `|`, and
  `type` aliases. **Not** generics, classes, `any`, or structural assignability
  — types are nominal by default (D-TYP-13); its `let` was dropped; `const`
  is a runtime immutable binding by default and `comptime const` is reserved
  for true compile-time constants.
- **Rust:** explicit error propagation at the call site (`?`) and
  compiler-checked error inspection, without `try`/`catch`. **Not** the borrow
  checker or traits.
- **Go:** conversion syntax `T(x)` for explicit casts (`u8(x)`) instead of
  `as`.
- **Zig:** no hidden control flow — no exceptions, no destructors, no operator
  overloading, no implicit conversions; `defer`; error unions `T | error`;
  explicit allocators; layout control; `comptime` instead of macros.
- **Odin:** newline-terminated statements with no semicolons; methods as
  plain functions with a `self` first parameter.
- **C:** prior art for what not to copy — semicolons, implicit conversions,
  NULL, libc as a required runtime. Interop with C remains a supported boundary.

## Why not Zig, Odin, C3, or Hare?

**Proposed (2026-12-21).** Nyx shares a great deal with all four: explicit
memory without a GC or borrow checker, systems-level control, and a rejection
of C's silent failure modes. The difference is that Nyx does not treat C as the
floor and aims to scale up to large, structured programs as well as down to
bare metal.

- **Zig:** shares explicit allocators, error unions, `defer`, and no hidden
  control flow. Zig keeps C interop and the C/C++ toolchain close to its core;
  Nyx puts C at the boundary and makes the language itself the foundation.
- **Odin:** shares manual memory, `defer`, and a pragmatic systems focus. Odin
  remains C-compatible and data-oriented at its center; Nyx is designed to
  grow into large programs without C as its substrate.
- **C3:** shares manual memory, compile-time features, and systems control. C3
  is an evolution of C with C compatibility as a central promise; Nyx is not a
  C successor and does not inherit C's syntax or runtime as the floor.
- **Hare:** shares manual memory, no GC, and a deliberately small runtime. Hare
  stays intentionally small and C-compatible; Nyx wants the same low-level
  clarity while scaling up as well as down.

**The honest caveat.** For the compiler itself, "no C underneath" is not
literal today: the compiler is OCaml, whose runtime is C code, and the v0.1
backend is LLVM, which is C++ code. Building and running the compiler therefore
depends on OCaml, LLVM, a C/C++ toolchain, a system linker, and the host libc.
Cross-linking per D-CMP-5 can also require a target sysroot/CRT, including libc
on `*-linux-gnu`. Read as a claim about the compiler's own toolchain, that
contradicts the purpose sentence. The sentence describes the language and its
intended program runtime (no C runtime by default), not the bootstrap compiler's
build environment.

## Open questions

- **Q-VIS-7** (Accepted 2026-12-21, user-ratified wording) The purpose sentence is the
  sentence under Purpose above, chosen by the user; earlier drafts are kept for comparison.
- **Q-VIS-8** (Closed 2026-12-20 by D-CMP-8) Self-hosting is deferred
  past 1.0; OCaml stays as the implementation language through 1.0.
  Self-hosting is not a Turing-completeness check.

All other Q-VIS questions are closed by the decisions above; the detailed
questions they raised now live in the domain documents (07, 12, 17, 18).

## Cross-references

- Audience and non-goals constrain [02 Types](02-types.md) and
  [07 Memory](07-memory.md).
- The v0.1 program constrains [04 Control flow](04-control-flow.md),
  [09 Standard library](09-standard-library.md), and
  [12 Compilation](12-compilation.md).
- C independence constrains [11 Systems access](11-systems-access.md) and
  [17 Runtime](17-runtime.md).
- Region-based memory constrains [07 Memory](07-memory.md).
- Interfaces unified with records constrains [02 Types](02-types.md).
- Compile-only constrains [14 Tooling](14-tooling.md).
