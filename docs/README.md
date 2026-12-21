# Nyx design documents

Working documents for the design of Nyx. Nothing in this directory is a
finished specification. Every document records **proposals**, the reasoning
behind them, and the questions that are still open.

The compiler will not be written from these documents until the decisions in
them are ratified. Treat them as a design notebook with stable addresses.

## How to read these

- Documents are numbered so cross-references stay stable.
- Decisions carry an ID of the form `D-<AREA>-<n>` and a status:

  | Status | Meaning |
  | --- | --- |
  | **Proposed** | Written down, not agreed. Expect it to change. |
  | **Accepted** | Agreed. May still be revised by a later decision. |
  | **Rejected** | Considered and dropped. The reasoning stays for the record. |
  | **Superseded** | Replaced by another decision. The replacement is linked. |

- Open questions carry an ID of the form `Q-<AREA>-<n>`. A question is closed
  when a decision answers it, or when we explicitly decide to drop it.
- **Provisional closures:** A closure line that cites a decision whose status
  is **Proposed** is provisional and pending ratification of that decision.
  Individual closure lines are not reworded; read such a closure as a pointer
  to the proposal rather than a settled answer.
- Standalone decision records go in `docs/decisions/` when a decision needs
  more argument than a section can hold. Template: `docs/decisions/0000-template.md`.

## The documents

| # | Document | Covers |
| --- | --- | --- |
| 00 | [Vision and overview](00-vision.md) | Purpose, audience, pillars, non-goals, what v0.1 is |
| 01 | [Syntax and grammar](01-syntax-and-grammar.md) | Lexing, literals, keywords, operators, formatter, grammar source |
| 02 | [Types](02-types.md) | Primitives, structs, enums, unions, arrays, slices, strings, pointers, optionals, tuples, aliases, casts |
| 03 | [Values and bindings](03-values-and-bindings.md) | Variables, constants, scope, shadowing, initialization |
| 04 | [Control flow](04-control-flow.md) | Conditionals, switch, loops, break/continue, return, **defer**/**errdefer** |
| 05 | [Functions](05-functions.md) | Parameters, returns, closures, recursion, methods, variadics |
| 06 | [Errors](06-errors.md) | Error values, propagation, handling, panics, asserts |
| 07 | [Memory](07-memory.md) | Allocators, stack vs heap, deallocation, pointer rules, layout |
| 08 | [Modules and packages](08-modules-and-packages.md) | Imports, visibility, namespacing, package manager, versioning |
| 09 | [Standard library](09-standard-library.md) | Collections, text, I/O, math, time, allocators, OS, formatting |
| 10 | [Concurrency](10-concurrency.md) | Threads, synchronization, atomics, message passing |
| 12 | [Compilation](12-compilation.md) | Type checker, IR, codegen, optimization, cross-compilation, incremental builds |
| 13 | [Metaprogramming](13-metaprogramming.md) | Compile-time evaluation, intrinsics, conditional compilation |
| 14 | [Tooling](14-tooling.md) | CLI, test framework, debugger, language server, docs, linter |
| 15 | [Diagnostics](15-diagnostics.md) | Message format, codes, fixes, machine-readable output, warnings |
| 16 | [Safety](16-safety.md) | Bounds checks, overflow, undefined behavior, uninitialized memory |
| 17 | [Runtime](17-runtime.md) | Entry point, startup, exit codes, panics, arguments, environment |
| 18 | [Specification and ecosystem](18-specification-and-ecosystem.md) | Spec, grammar, examples, editor support, compatibility policy |


## Settled so far

Everything else is **Proposed**. The following decisions remain **Accepted**:

| Date | Decision | Where |
|------|----------|-------|
| 2026-12-19 | Pillars, non-goals, audience; C is a guest, not the host | [00](00-vision.md) D-VIS-2, 3, 4, 6 |
| 2026-12-19 | Non-goals for 1.0 | [00](00-vision.md) D-VIS-3 |

## Known gaps in the outline

These are not covered by any document yet. Each is large enough to deserve its
own section rather than a footnote:

- **Generics / parametric polymorphism.** Decided *against* for v0 (D-TYP-21);
  if they return, the direction is locked (Q-TYP-1): `comptime` type
  parameters, not dedicated syntax.
- **Traits / interfaces / type classes.** Interfaces are unified with structs
  and records ([00](00-vision.md) D-VIS-7, [02](02-types.md) D-TYP-13); with
  types nominal by default (D-TYP-13), interfaces are nominal vtable structs
  and satisfaction is explicit construction ([02](02-types.md) D-TYP-19);
  Q-TYP-10 is closed.
- **Pattern matching.** Defined via `switch` with patterns in
  [`04-control-flow.md`](04-control-flow.md) (D-CTL-2, amended 2026-12-20).
  Supports literal, range, tag-only, and payload patterns with comma-separated
  bindings (`|x, y, z|`), optional `=>` separator, guard clauses, and
  exhaustiveness checking. No separate `match` construct.
- **Operator overloading / implicit conversions.** Decided *against* as part of
  the no-hidden-control-flow pillar ([00](00-vision.md)); no method named `+`,
  no implicit numeric widening.
- **Attributes / annotations.** Layout control, FFI markers, and intrinsics all
  need a surface syntax; it is not defined anywhere yet.
- **ABI and stability policy.** What is stable across compiler versions, and
  what C interop guarantees we make.
- **Embedding and scripting.** Whether Nyx can be called from C or OCaml as a
  library, and whether there is an interpreter mode.
- **Documentation comments.** Their syntax and extraction rules.
- **Build configuration.** `nyx.toml` is assumed in
  [08](08-modules-and-packages.md), but its schema is unwritten.

## Working process

1. Write the proposal down as a decision with a status of **Proposed**.
2. Argue it in the open questions of the same document, or in a decision record.
3. Ratify it by changing the status. Record the date and, if the decision
   changed during discussion, what changed.
4. If a later decision contradicts an accepted one, do not edit history:
   mark the old one **Superseded** and link the replacement.

The point of the exercise is that a reader six months from now can tell the
difference between "we chose this" and "someone typed this once".
