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


## Standalone decision records

Standalone decision records in [`decisions/`](decisions/), excluding the template:

| ID | title | status | file |
| --- | --- | --- | --- |
| D-TYP-10 | Tuples | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0001-D-TYP-10-tuples.md](decisions/0001-D-TYP-10-tuples.md) |
| D-CMP-3 | Backend | Proposed | [decisions/0002-D-CMP-3-backend.md](decisions/0002-D-CMP-3-backend.md) |
| D-CMP-4 | Optimization levels | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0003-D-CMP-4-optimization-levels.md](decisions/0003-D-CMP-4-optimization-levels.md) |
| D-CMP-6 | Build modes | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0004-D-CMP-6-build-modes.md](decisions/0004-D-CMP-6-build-modes.md) |
| D-CMP-5 | Cross-compilation | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0005-D-CMP-5-cross-compilation.md](decisions/0005-D-CMP-5-cross-compilation.md) |
| D-CMP-7 | Incremental builds | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0006-D-CMP-7-incremental-builds.md](decisions/0006-D-CMP-7-incremental-builds.md) |
| D-CMP-8 | Implementation language and bootstrap | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0007-D-CMP-8-implementation-language.md](decisions/0007-D-CMP-8-implementation-language.md) |
| D-MOD-6 | Versioning | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0008-D-MOD-6-versioning.md](decisions/0008-D-MOD-6-versioning.md) |
| D-DIA-1 | Diagnostic Output Formats (Human & JSON) | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0009-D-DIA-1-diagnostic-output-formats.md](decisions/0009-D-DIA-1-diagnostic-output-formats.md) |
| D-DIA-2 | Error codes | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0010-D-DIA-2-error-codes.md](decisions/0010-D-DIA-2-error-codes.md) |
| D-DIA-3 | Suggestions and fixes | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0011-D-DIA-3-suggestions-and-fixes.md](decisions/0011-D-DIA-3-suggestions-and-fixes.md) |
| D-DIA-4 | Machine-readable output | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0012-D-DIA-4-machine-readable-output.md](decisions/0012-D-DIA-4-machine-readable-output.md) |
| D-DIA-5 | Spans | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0013-D-DIA-5-spans.md](decisions/0013-D-DIA-5-spans.md) |
| D-DIA-6 | Warning policy | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0014-D-DIA-6-warning-policy.md](decisions/0014-D-DIA-6-warning-policy.md) |
| D-DIA-7 | Limits and behavior | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0015-D-DIA-7-limits-and-behavior.md](decisions/0015-D-DIA-7-limits-and-behavior.md) |
| D-ECO-1 | Shape of the spec | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0016-D-ECO-1-shape-of-the-spec.md](decisions/0016-D-ECO-1-shape-of-the-spec.md) |
| D-ECO-2 | Grammar as a single source of truth | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0017-D-ECO-2-grammar-as-single-source-of-truth.md](decisions/0017-D-ECO-2-grammar-as-single-source-of-truth.md) |
| D-ECO-3 | Examples corpus | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0018-D-ECO-3-examples-corpus.md](decisions/0018-D-ECO-3-examples-corpus.md) |
| D-ECO-4 | Reference implementation | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0019-D-ECO-4-reference-implementation.md](decisions/0019-D-ECO-4-reference-implementation.md) |
| D-ECO-5 | Language versions | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0020-D-ECO-5-language-versions.md](decisions/0020-D-ECO-5-language-versions.md) |
| D-ECO-6 | Compatibility matrix | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0021-D-ECO-6-compatibility-matrix.md](decisions/0021-D-ECO-6-compatibility-matrix.md) |
| D-ECO-7 | Deprecation | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0022-D-ECO-7-deprecation.md](decisions/0022-D-ECO-7-deprecation.md) |
| D-ECO-8 | Editor support | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0023-D-ECO-8-editor-support.md](decisions/0023-D-ECO-8-editor-support.md) |
| D-ECO-9 | Governance | Proposed | [decisions/0024-D-ECO-9-governance.md](decisions/0024-D-ECO-9-governance.md) |
| D-CTL-2 | `switch` with patterns: Syntax amendment (optional `=>`, comma-separated payloads) | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0025-D-CTL-2-switch-pattern-syntax-amendment.md](decisions/0025-D-CTL-2-switch-pattern-syntax-amendment.md) |
| D-MEM-9 | No Move Keyword / Affine Move Semantics | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0026-D-MEM-9-no-move-keyword.md](decisions/0026-D-MEM-9-no-move-keyword.md) |
| D-MEM-10 | Allocator Failure Returns Error Union | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0027-D-MEM-10-allocator-failure-error-union.md](decisions/0027-D-MEM-10-allocator-failure-error-union.md) |
| D-MEM-11 | defer Runs After Return Expression Evaluation | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0028-D-MEM-11-defer-after-return.md](decisions/0028-D-MEM-11-defer-after-return.md) |
| D-MEM-12 | no_std / No-Allocator Mode | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0029-D-MEM-12-no-std-mode.md](decisions/0029-D-MEM-12-no-std-mode.md) |
| D-MEM-13 | Debug Poisoning of Freed Memory | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0030-D-MEM-13-debug-poison-freed-memory.md](decisions/0030-D-MEM-13-debug-poison-freed-memory.md) |
| D-MEM-14 | Explicit Lexical Regions via defer | Proposed | [decisions/0031-D-MEM-14-explicit-lexical-regions.md](decisions/0031-D-MEM-14-explicit-lexical-regions.md) |
| D-SAF-12 | Hard Soundness Guarantee for Safe Code | Proposed | [decisions/0032-D-SAF-12-hard-soundness-guarantee.md](decisions/0032-D-SAF-12-hard-soundness-guarantee.md) |
| D-SAF-8 | Explicit Integer Conversion with @int_cast(x) | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0033-D-SAF-8-explicit-int-cast.md](decisions/0033-D-SAF-8-explicit-int-cast.md) |
| D-SAF-9 | Stack Overflow Checks via LLVM Stack Probes | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0034-D-SAF-9-stack-overflow-checks.md](decisions/0034-D-SAF-9-stack-overflow-checks.md) |
| D-SAF-10 | release-fast Retains Soundness-Critical Checks | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0035-D-SAF-10-release-fast-soundness-checks.md](decisions/0035-D-SAF-10-release-fast-soundness-checks.md) |
| D-SAF-11 | Undisableable std assert vs debug_assert | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0036-D-SAF-11-undisableable-std-assert.md](decisions/0036-D-SAF-11-undisableable-std-assert.md) |
| D-ERR-9 | Disallow `?` Inside `defer` Blocks | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0037-D-ERR-9-err-1.md](decisions/0037-D-ERR-9-err-1.md) |
| D-ERR-10 | Errors Cross Threads by Value | Proposed | [decisions/0038-D-ERR-10-errors-across-threads.md](decisions/0038-D-ERR-10-errors-across-threads.md) |
| D-ERR-11 | Explicit Error/Optional Conversion Only | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0039-D-ERR-11-error-optional-conversion.md](decisions/0039-D-ERR-11-error-optional-conversion.md) |
| D-ERR-12 | Error Tags Are Opaque and ABI-Unstable | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0040-D-ERR-12-error-tag-numeric-values.md](decisions/0040-D-ERR-12-error-tag-numeric-values.md) |
| D-CON-8 | Structured Concurrency via `std.thread.scope` | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0041-D-CON-8-structured-concurrency.md](decisions/0041-D-CON-8-structured-concurrency.md) |
| D-CON-9 | Panics on join | Superseded | [decisions/0042-D-CON-9-panic-on-join.md](decisions/0042-D-CON-9-panic-on-join.md) |
| D-CON-10 | Cancellation via CancelToken | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0043-D-CON-10-cancellation-token.md](decisions/0043-D-CON-10-cancellation-token.md) |
| D-CON-11 | Lock-Free Atomics Guarantee | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0044-D-CON-11-lock-free-atomics.md](decisions/0044-D-CON-11-lock-free-atomics.md) |
| D-CON-12 | Thread Pool in std | Proposed | [decisions/0045-D-CON-12-thread-pool-in-std.md](decisions/0045-D-CON-12-thread-pool-in-std.md) |
| D-SYN-10 | Require Explicit Main Entry Point | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0046-D-SYN-10-main-less-form.md](decisions/0046-D-SYN-10-main-less-form.md) |
| D-SYN-11 | Canonical Line Width: 100 Characters | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0047-D-SYN-11-line-width-100.md](decisions/0047-D-SYN-11-line-width-100.md) |
| D-VAL-8 | Irrefutable-Only Patterns in Bare Bindings | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0048-D-VAL-8-irrefutable-bindings.md](decisions/0048-D-VAL-8-irrefutable-bindings.md) |
| D-VAL-9 | No Function-Local Mutable Static Storage | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0049-D-VAL-9-no-local-static.md](decisions/0049-D-VAL-9-no-local-static.md) |
| D-FUN-7 | No Inline Keyword; #[inline] Attribute as Hint | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0050-D-FUN-7-inline-attribute.md](decisions/0050-D-FUN-7-inline-attribute.md) |
| D-FUN-8 | extern "C" Plus Parameterized #[callconv] | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0051-D-FUN-8-callconv-attribute.md](decisions/0051-D-FUN-8-callconv-attribute.md) |
| D-FUN-9 | Order-Independent Top-Level Declarations | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0052-D-FUN-9-no-forward-declarations.md](decisions/0052-D-FUN-9-no-forward-declarations.md) |
| D-FUN-10 | self by Value Allowed with Lint | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0053-D-FUN-10-self-by-value.md](decisions/0053-D-FUN-10-self-by-value.md) |
| D-FUN-6 | Receiver Rules: Single-Step Auto-ref / Auto-deref | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0054-D-FUN-6-receiver-rules.md](decisions/0054-D-FUN-6-receiver-rules.md) |
| D-CTL-8 | Runtime semantics of `unreachable` | Proposed | [decisions/0055-D-CTL-8-unreachable-runtime-semantics.md](decisions/0055-D-CTL-8-unreachable-runtime-semantics.md) |
| D-MOD-9 | Package Registry & Operator | Proposed | [decisions/0056-D-MOD-9-package-registry.md](decisions/0056-D-MOD-9-package-registry.md) |
| D-MOD-10 | Duplicate Module Names Across Packages | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0057-D-MOD-10-duplicate-modules.md](decisions/0057-D-MOD-10-duplicate-modules.md) |
| D-MOD-11 | Target-Conditional Dependencies | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0058-D-MOD-11-target-deps.md](decisions/0058-D-MOD-11-target-deps.md) |
| D-MOD-12 | No Build Script Hook | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0059-D-MOD-12-build-hook.md](decisions/0059-D-MOD-12-build-hook.md) |
| D-MOD-13 | Circular Imports | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [decisions/0060-D-MOD-13-circular-imports.md](decisions/0060-D-MOD-13-circular-imports.md) |
| D-CON-14 | Panics on join (revised) | Superseded | [decisions/0061-D-CON-14-panic-terminates-process.md](decisions/0061-D-CON-14-panic-terminates-process.md) |
| D-ERR-13 | Panics unwind to the task boundary | Accepted (user-ratified 2026-12-21) for the direction only | [decisions/0062-D-ERR-13-panics-unwind-to-task-boundary.md](decisions/0062-D-ERR-13-panics-unwind-to-task-boundary.md) |

## Inline decisions

Decisions defined inline in the numbered documents:

| ID | title | status | document |
| --- | --- | --- | --- |
| D-VIS-1 | Foundations | Accepted (2026-12-19) | [00-vision.md](00-vision.md) |
| D-VIS-2 | Pillars | Accepted (2026-12-19) | [00-vision.md](00-vision.md) |
| D-VIS-3 | Non-goals for 1.0 | Accepted (2026-12-19) | [00-vision.md](00-vision.md) |
| D-VIS-4 | Audience | Accepted (2026-12-19) | [00-vision.md](00-vision.md) |
| D-VIS-5 | Memory model at a glance | Accepted (2026-12-19) | [00-vision.md](00-vision.md) |
| D-VIS-8 | Targets | Accepted (2026-12-19) | [00-vision.md](00-vision.md) |
| D-VIS-9 | Delivery model | Accepted (2026-12-19) | [00-vision.md](00-vision.md) |
| D-VIS-10 | Stability | Accepted (2026-12-19) | [00-vision.md](00-vision.md) |
| D-SYN-1 | Source encoding | Accepted (2026-12-19) | [01-syntax-and-grammar.md](01-syntax-and-grammar.md) |
| D-SYN-2 | Statements end at newlines; there are no semicolons | Accepted (2026-12-19) | [01-syntax-and-grammar.md](01-syntax-and-grammar.md) |
| D-SYN-3 | Comments | Accepted (2026-12-19) | [01-syntax-and-grammar.md](01-syntax-and-grammar.md) |
| D-SYN-4 | Literals | Accepted (2026-12-19) | [01-syntax-and-grammar.md](01-syntax-and-grammar.md) |
| D-SYN-5 | Identifiers and keywords | Accepted (2026-12-19) | [01-syntax-and-grammar.md](01-syntax-and-grammar.md) |
| D-SYN-6 | Operators and precedence | Accepted (2026-12-19) | [01-syntax-and-grammar.md](01-syntax-and-grammar.md) |
| D-SYN-7 | Formatter contract | Accepted (2026-12-19) | [01-syntax-and-grammar.md](01-syntax-and-grammar.md) |
| D-SYN-8 | Declaration syntax | Accepted (2026-12-19) | [01-syntax-and-grammar.md](01-syntax-and-grammar.md) |
| D-SYN-9 | Evaluation order | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [01-syntax-and-grammar.md](01-syntax-and-grammar.md) |
| D-TYP-1 | Sized integers only | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [02-types.md](02-types.md) |
| D-TYP-2 | Floats | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [02-types.md](02-types.md) |
| D-TYP-3 | Bool only | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [02-types.md](02-types.md) |
| D-TYP-4 | Structs are record declarations | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [02-types.md](02-types.md) |
| D-TYP-19 | Interfaces as vtable structs (Option B) | Accepted (2026-12-19) | [02-types.md](02-types.md) |
| D-TYP-13 | Assignability is nominal | Accepted (2026-12-19) | [02-types.md](02-types.md) |
| D-TYP-14 | Anonymous record types and literals | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [02-types.md](02-types.md) |
| D-TYP-15 | Optional fields | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [02-types.md](02-types.md) |
| D-TYP-16 | Unions | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [02-types.md](02-types.md) |
| D-TYP-17 | Literal types | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [02-types.md](02-types.md) |
| D-TYP-5 | Enums and untagged-union status | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [02-types.md](02-types.md) |
| D-TYP-18 | No `any`, no `unknown` | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [02-types.md](02-types.md) |
| D-TYP-6 | Arrays, slices, many-pointers | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [02-types.md](02-types.md) |
| D-TYP-7 | Strings | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [02-types.md](02-types.md) |
| D-TYP-8 | Pointers and nullability | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [02-types.md](02-types.md) |
| D-TYP-9 | Optionals | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [02-types.md](02-types.md) |
| D-TYP-10 | Tuples | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [02-types.md](02-types.md) |
| D-TYP-11 | Type aliases | Accepted (2026-12-19) | [02-types.md](02-types.md) |
| D-TYP-12 | Casting rules | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [02-types.md](02-types.md) |
| D-TYP-21 | No generics in v0 | Accepted (2026-12-19) | [02-types.md](02-types.md) |
| D-TYP-22 | Generics via `comptime` type parameters (direction) | Accepted (user-ratified 2026-12-21; direction only) | [02-types.md](02-types.md) |
| D-VAL-1 | Binding forms | Accepted (2026-12-19) | [03-values-and-bindings.md](03-values-and-bindings.md) |
| D-VAL-2 | Constants and `comptime const` | Accepted (2026-12-19) | [03-values-and-bindings.md](03-values-and-bindings.md) |
| D-VAL-3 | Scope rules | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [03-values-and-bindings.md](03-values-and-bindings.md) |
| D-VAL-4 | Shadowing | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [03-values-and-bindings.md](03-values-and-bindings.md) |
| D-VAL-5 | Initialization | Accepted (2026-12-19) | [03-values-and-bindings.md](03-values-and-bindings.md) |
| D-VAL-6 | Assignment and destructuring | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [03-values-and-bindings.md](03-values-and-bindings.md) |
| D-VAL-7 | Module-level state | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [03-values-and-bindings.md](03-values-and-bindings.md) |
| D-CTL-1 | `if` / `else` | Accepted (2026-12-19) | [04-control-flow.md](04-control-flow.md) |
| D-CTL-2 | `switch` | Accepted (2026-12-19) | [04-control-flow.md](04-control-flow.md) |
| D-CTL-3 | Two loop forms | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [04-control-flow.md](04-control-flow.md) |
| D-CTL-4 | `break` and `continue` | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [04-control-flow.md](04-control-flow.md) |
| D-CTL-5 | `return` | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [04-control-flow.md](04-control-flow.md) |
| D-CTL-6 | `defer` and `errdefer` | Accepted (2026-12-19) | [04-control-flow.md](04-control-flow.md) |
| D-CTL-7 | Unreachable code | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [04-control-flow.md](04-control-flow.md) |
| D-FUN-1 | Tuple returns | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [05-functions.md](05-functions.md) |
| D-FUN-2 | Value capture only | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [05-functions.md](05-functions.md) |
| D-FUN-3 | Recursion and TCO | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [05-functions.md](05-functions.md) |
| D-FUN-4 | Methods | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [05-functions.md](05-functions.md) |
| D-FUN-5 | Rest parameters | Proposed | [05-functions.md](05-functions.md) |
| D-FUN-6 | receiver auto-ref/deref | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [05-functions.md](05-functions.md) |
| D-ERR-1 | Errors are values | Superseded (2026-12-20) by D-ERR-7 | [06-errors.md](06-errors.md) |
| D-ERR-2 | Closed error sets | Superseded (2026-12-20) by D-ERR-8 | [06-errors.md](06-errors.md) |
| D-ERR-3 | Propagation and handling | Accepted (2026-12-19) | [06-errors.md](06-errors.md) |
| D-ERR-4 | Panics | Proposed (2026-12-20) | [06-errors.md](06-errors.md) |
| D-ERR-5 | Asserts | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [06-errors.md](06-errors.md) |
| D-ERR-6 | Error context | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [06-errors.md](06-errors.md) |
| D-ERR-7 | Error unions and the `error` type | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [06-errors.md](06-errors.md) |
| D-ERR-8 | Error enums | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [06-errors.md](06-errors.md) |
| D-MEM-1 | Manual memory, no GC, no borrow checker | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [07-memory.md](07-memory.md) |
| D-MEM-2 | Allocators are explicit | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [07-memory.md](07-memory.md) |
| D-MEM-3 | Stack and heap | Rejected | [07-memory.md](07-memory.md) |
| D-MEM-4 | Deallocation | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [07-memory.md](07-memory.md) |
| D-MEM-5 | Pointer rules | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [07-memory.md](07-memory.md) |
| D-MEM-6 | Layout control | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [07-memory.md](07-memory.md) |
| D-MEM-7 | Allocators shipped in v0 | Proposed | [07-memory.md](07-memory.md) |
| D-MEM-8 | Allocations are initialized | Accepted (2026-12-19) | [07-memory.md](07-memory.md) |
| D-MOD-1 | File is module, directory is package | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [08-modules-and-packages.md](08-modules-and-packages.md) |
| D-MOD-2 | Imports are a compiler intrinsic | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [08-modules-and-packages.md](08-modules-and-packages.md) |
| D-MOD-3 | Visibility | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [08-modules-and-packages.md](08-modules-and-packages.md) |
| D-MOD-4 | Namespacing | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [08-modules-and-packages.md](08-modules-and-packages.md) |
| D-MOD-5 | Manifest and manager | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [08-modules-and-packages.md](08-modules-and-packages.md) |
| D-MOD-6 | Versioning | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [08-modules-and-packages.md](08-modules-and-packages.md) |
| D-MOD-7 | Module structure | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [08-modules-and-packages.md](08-modules-and-packages.md) |
| D-MOD-8 | Single-file programs | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [08-modules-and-packages.md](08-modules-and-packages.md) |
| D-STD-1 | Namespaces and naming | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [09-standard-library.md](09-standard-library.md) |
| D-STD-2 | Concrete collections | Proposed (2026-12-20) | [09-standard-library.md](09-standard-library.md) |
| D-STD-3 | String library | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [09-standard-library.md](09-standard-library.md) |
| D-STD-4 | Formatting | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [09-standard-library.md](09-standard-library.md) |
| D-STD-5 | I/O | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [09-standard-library.md](09-standard-library.md) |
| D-STD-6 | Files and paths | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [09-standard-library.md](09-standard-library.md) |
| D-STD-7 | Math | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [09-standard-library.md](09-standard-library.md) |
| D-STD-8 | Time | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [09-standard-library.md](09-standard-library.md) |
| D-STD-9 | OS interface | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [09-standard-library.md](09-standard-library.md) |
| D-STD-10 | Scope of v0.1 | Proposed (2026-12-20) | [09-standard-library.md](09-standard-library.md) |
| D-CON-1 | Lightweight tasks | Proposed (2026-12-20) | [10-concurrency.md](10-concurrency.md) |
| D-CON-2 | Spawning | Proposed (2026-12-20) | [10-concurrency.md](10-concurrency.md) |
| D-CON-3 | Synchronization primitives | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [10-concurrency.md](10-concurrency.md) |
| D-CON-4 | Atomics | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [10-concurrency.md](10-concurrency.md) |
| D-CON-5 | Message passing | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [10-concurrency.md](10-concurrency.md) |
| D-CON-6 | Data races are undefined behavior | Proposed (2026-12-20) | [10-concurrency.md](10-concurrency.md) |
| D-CON-7 | Thread-local storage | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [10-concurrency.md](10-concurrency.md) |
| D-SYS-1 | C interop | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [11-systems-access.md](11-systems-access.md) |
| D-SYS-2 | Inline assembly | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [11-systems-access.md](11-systems-access.md) |
| D-SYS-3 | No libc by default; the OS layer is a target layer | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [11-systems-access.md](11-systems-access.md) |
| D-SYS-4 | Volatile | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [11-systems-access.md](11-systems-access.md) |
| D-SYS-5 | Raw memory | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [11-systems-access.md](11-systems-access.md) |
| D-SYS-6 | Endianness | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [11-systems-access.md](11-systems-access.md) |
| D-SYS-7 | Bit operations | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [11-systems-access.md](11-systems-access.md) |
| D-SYS-8 | `unsafe` is a block | Accepted (2026-12-19) | [11-systems-access.md](11-systems-access.md) |
| D-CMP-1 | Stages | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [12-compilation.md](12-compilation.md) |
| D-CMP-2 | Intermediate representation | Proposed (2026-12-20) | [12-compilation.md](12-compilation.md) |
| D-CMP-3 | Backend | Proposed (2026-12-20, user override) | [12-compilation.md](12-compilation.md) |
| D-CMP-4 | Optimization levels | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [12-compilation.md](12-compilation.md) |
| D-CMP-5 | Cross-compilation | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [12-compilation.md](12-compilation.md) |
| D-CMP-6 | Build modes | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [12-compilation.md](12-compilation.md) |
| D-CMP-7 | Incremental builds | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [12-compilation.md](12-compilation.md) |
| D-CMP-8 | Implementation language and bootstrap | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [12-compilation.md](12-compilation.md) |
| D-MET-1 | `comptime` | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [13-metaprogramming.md](13-metaprogramming.md) |
| D-MET-2 | No generics in v0 | Accepted (2026-12-19) | [13-metaprogramming.md](13-metaprogramming.md) |
| D-MET-3 | Intrinsic namespace | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [13-metaprogramming.md](13-metaprogramming.md) |
| D-MET-4 | Conditional compilation | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [13-metaprogramming.md](13-metaprogramming.md) |
| D-TOO-1 | Commands | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [14-tooling.md](14-tooling.md) |
| D-TOO-2 | Exit codes | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [14-tooling.md](14-tooling.md) |
| D-TOO-3 | Built-in test framework | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [14-tooling.md](14-tooling.md) |
| D-TOO-4 | Test output | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [14-tooling.md](14-tooling.md) |
| D-TOO-5 | Debug info and debuggers | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [14-tooling.md](14-tooling.md) |
| D-TOO-6 | LSP scope | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [14-tooling.md](14-tooling.md) |
| D-TOO-7 | Editor support | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [14-tooling.md](14-tooling.md) |
| D-TOO-8 | Doc generation | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [14-tooling.md](14-tooling.md) |
| D-TOO-9 | Lint rules | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [14-tooling.md](14-tooling.md) |
| D-DIA-1 | Diagnostic Output Formats (Human & JSON) | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [15-diagnostics.md](15-diagnostics.md) |
| D-DIA-2 | Error codes | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [15-diagnostics.md](15-diagnostics.md) |
| D-DIA-3 | Suggestions and fixes | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [15-diagnostics.md](15-diagnostics.md) |
| D-DIA-4 | Machine-readable output | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [15-diagnostics.md](15-diagnostics.md) |
| D-DIA-5 | Spans | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [15-diagnostics.md](15-diagnostics.md) |
| D-DIA-6 | Warning policy | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [15-diagnostics.md](15-diagnostics.md) |
| D-DIA-7 | Limits and behavior | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [15-diagnostics.md](15-diagnostics.md) |
| D-SAF-1 | Bounds checks | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [16-safety.md](16-safety.md) |
| D-SAF-2 | Integer overflow | Accepted (2026-12-19) | [16-safety.md](16-safety.md) |
| D-SAF-3 | Undefined behavior policy | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [16-safety.md](16-safety.md) |
| D-SAF-4 | Uninitialized memory | Rejected (2026-12-19) | [16-safety.md](16-safety.md) |
| D-SAF-5 | Null | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [16-safety.md](16-safety.md) |
| D-SAF-6 | The unsafe boundary | Accepted (2026-12-19) | [16-safety.md](16-safety.md) |
| D-SAF-7 | Debug-mode instrumentation | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [16-safety.md](16-safety.md) |
| D-RUN-1 | `main` | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [17-runtime.md](17-runtime.md) |
| D-RUN-2 | Startup | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [17-runtime.md](17-runtime.md) |
| D-RUN-3 | Exit codes | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [17-runtime.md](17-runtime.md) |
| D-RUN-4 | Panics | Proposed (2026-12-20) | [17-runtime.md](17-runtime.md) |
| D-RUN-5 | Arguments and environment | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [17-runtime.md](17-runtime.md) |
| D-RUN-6 | Signals and cleanup | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [17-runtime.md](17-runtime.md) |
| D-ECO-1 | Shape of the spec | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [18-specification-and-ecosystem.md](18-specification-and-ecosystem.md) |
| D-ECO-2 | Grammar as a single source of truth | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [18-specification-and-ecosystem.md](18-specification-and-ecosystem.md) |
| D-ECO-3 | Examples corpus | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [18-specification-and-ecosystem.md](18-specification-and-ecosystem.md) |
| D-ECO-4 | Reference implementation | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [18-specification-and-ecosystem.md](18-specification-and-ecosystem.md) |
| D-ECO-5 | Language versions | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [18-specification-and-ecosystem.md](18-specification-and-ecosystem.md) |
| D-ECO-6 | Compatibility matrix | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [18-specification-and-ecosystem.md](18-specification-and-ecosystem.md) |
| D-ECO-7 | Deprecation | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [18-specification-and-ecosystem.md](18-specification-and-ecosystem.md) |
| D-ECO-8 | Editor support | Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) | [18-specification-and-ecosystem.md](18-specification-and-ecosystem.md) |
| D-ECO-9 | Governance | Proposed (2026-12-20) | [18-specification-and-ecosystem.md](18-specification-and-ecosystem.md) |

## Settled so far

Everything else is **Proposed**. The following decisions remain **Accepted**:

| Date | Decision | Where |
|------|----------|-------|
| 2026-12-19 | Pillars, non-goals, audience; C is a guest, not the host | [00](00-vision.md) D-VIS-2, 3, 4, 6 |
| 2026-12-19 | Non-goals for 1.0 | [00](00-vision.md) D-VIS-3 |
| 2026-12-21 | Purpose sentence (user-ratified) | [00](00-vision.md) Purpose (Q-VIS-7) |
| 2026-12-21 | Generics direction: `comptime` type parameters; v0 has built-in containers only, evaluator is pre-1.0 | [02](02-types.md) D-TYP-22 |
| 2026-12-21 | Panic unwinds only to the task boundary, is observed at `join`, and has no `recover()` (direction only) | [D-ERR-13](decisions/0062-D-ERR-13-panics-unwind-to-task-boundary.md) |
| 2026-12-21 | Digest decisions other than the holdouts still marked Proposed (user-ratified 2026-12-21; originally accepted 2026-12-20) | all numbered docs and `decisions/` |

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
- **Attributes / annotations.** Attributes use `#[ … ]` bracket syntax (for
  layout control and FFI markers), while intrinsics use the `@` prefix
  (Q-SYN-4).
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
