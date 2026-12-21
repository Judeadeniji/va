# 12 — Compilation

**Status:** Working draft. Nothing here is ratified.

## Scope

The compiler pipeline, the intermediate representation, the backend choice,
optimization, cross-compilation, build modes, and incremental builds. This is
the document that most directly constrains the OCaml implementation.

## Pipeline

### D-CMP-1 — Stages

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** The compiler is split into separate stages:
source → lex → parse → resolve → typecheck → lower → optimize → codegen → link.
Each stage is a separate OCaml module with a stable input/output type, so that
`nyx check` can stop after typecheck and `nyx dump --ir` can stop after lower.

**Why.** Staged compilation enables incremental checks, IR dumping, and
modular optimization without forcing the full pipeline on every invocation.

**Alternatives.** A single-pass compiler. Rejected: staged pipeline provides
better tooling and separate compilation guarantees.

### D-CMP-2 — Intermediate representation

**Proposed (2026-12-20).** The compiler uses a custom SSA-based IR with explicit basic blocks, typed values, and no implicit memory model beyond loads and stores. Textual dump format is available for tests and for `nyx dump --ir`.

**Why.** A custom IR is a liability in the long run (optimization passes are expensive to write), but it is the only way to keep the compiler small enough to understand in v0. The alternative is to borrow an existing IR.

**Amendments.** Use QBE as the intermediate IR for v0.1, with the IR designed so the backend can be swapped later. Emitting C is tempting but teaches the wrong lessons about UB and diagnostics.

**Alternatives.** Use LLVM IR directly (skip the custom IR); use QBE as the
backend (small, textual, C-like). Both are on the table for the backend
decision below.

### D-CMP-3 — Backend

**Proposed (2026-12-20, user override).** Previously marked Accepted (2026-12-20, user override); reset to Proposed pending re-ratification. LLVM as the v0.1 code-generation backend,
fed by a clean internal IR pipeline (HIR/MIR) for typechecking, narrowing,
diagnostics, and safety lowering. The internal IR (HIR/MIR) preserves
language-level invariants—exhaustiveness, union/optional narrowing, error-union
control flow, explicit conversions, and non-RAII liveness/bounds contracts—
resolved before LLVM emission. MIR is structured for the language's semantics
and testability, not as an abstract cross-backend shim.

Proposal (option A, not yet chosen by the user): **Roadmap and platform caveat.** LLVM for v0.1; native backend is a stated 1.x goal; the toolchain is not C-free until then. On macOS and Windows, even "libc-free" programs call system libraries, because raw syscalls aren't stable there.

**Toolchain & Pinning Rules.**
- Pinned major/minor release: CI, developer docs, and compiler tests must pin a
  single LLVM major version (and tested minor/toolchain release) for v0.1;
  upgrades are explicit migration commits, not silent environment drift.
- Emission format & verification: One emission boundary (textual IR .ll or
  bindings) for v0.1, with IR verification in CI, and target triples gated on
  tested ABI/datalayout fixtures.
- FFI & layout ownership: MIR-to-LLVM lowering owns target data layout, struct/
  aggregate calling conventions, and cstr/pointer boundary conversions rather than
  deferring to implicit target defaults.

**Explicit UB & Invariant Containment.**
- No undefined / no NaN: Lowering must emit explicit runtime checks or traps for
  bounds, integer overflow/division-by-zero (per safety rules), and non-finite
  float operations rather than relying on unguarded IEEE/LLVM defaults.
- Strict IR attributes: Emit explicit value/non-null/no-alias contracts where
  verified by the frontend, and avoid speculative nsw/nuw/fast-math flags unless
  proven sound for the source construct.
- No silent poison propagation: Treat LLVM poison/undef as forbidden in
  generated code; uninitialized values are rejected before lowering.

**Why.** Separates semantic/safety checks into a clean HIR/MIR layer while paying
the LLVM lowering, ABI, and pinning cost once for mature optimization passes,
broader target support, and debug info.

### D-CMP-4 — Optimization levels

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `-O0` (no optimization, debug info on), `-O1`, `-O2`
(default for release), `-O3` (aggressive), `-Os` (size). The level selects a pass
pipeline; it does not change program semantics.

**Why.** Levels are a familiar interface, and users will ask for them whether
or not they exist.

### D-CMP-5 — Cross-compilation

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Targets are named by triple (`x86_64-linux-gnu`,
`aarch64-linux-gnu`, `x86_64-windows-msvc`). `nyx build --target` selects one.
The standard library is compiled per target from source; there are no prebuilt
target libraries in v0.

**Cross-platform from day 1 (D-VIS-8).** The front end, type checker, and IR
have no target-dependent rules. Target specifics — pointer width, alignment,
endianness, calling convention, platform layer — live in a target description
that codegen and `std` read. Linux/x86-64 is the first target brought up, not a
special case in the compiler.

**Linker sub-question resolved.** `nyx build` invokes a target-matched linker
(such as `lld` or a configured `--linker`) for native host builds or when a
cross-linker is provided; otherwise it cleanly emits object files
(`--emit=obj`) with a clear diagnostic naming the missing target linker.
Unrecognized triples are rejected upfront.

**OS sysroot/CRT boundary.** `--emit=obj` works out of the box anywhere. 
Producing a linked binary for a foreign target requires that target's sysroot/SDK
(e.g., `crt1.o`/`libc` for `*-linux-gnu`, Windows SDK/CRT import .libs for
`x86_64-windows-msvc`).

**Integer width opacity.** To uphold "no target-dependent rules in the type
checker," `usize` and `isize` are treated as distinct integer types rather than
silently aliasing them to `u64`/`i64` on 64-bit hosts—otherwise code that
typechecks locally will break when targeting 32-bit architectures later.

**Platform layer via typed target constants.** Note that std reads the target
description via typed compile-time target constants (pruned in MIR/lowering)
rather than unparsed preprocessor blocks, ensuring all platform branches remain
syntax- and type-checked.

**Why.** Minimum cross-platform support from day 1 without forcing prebuilt
libraries. Separates target-specific concerns into a target description layer.

### D-CMP-6 — Build modes

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Three modes selected by distinct flags:

| Mode | Flags | Safety checks | Debug info |
| --- | --- | --- | --- |
| debug | (default) | all on | yes |
| release-safe | `--release-safe` | all on | optional |
| release-fast | `--release-fast` | bounds off, overflow wraps | no |
| release-small | `--release-small` | all on | no |

**Why.** The three-way split between "safe", "fast", and "small" is the
minimum that covers real use. A single `--release` flag forces users to choose
between correctness checks and performance, which is the wrong trade to force.

### D-CMP-7 — Incremental builds

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Per-module content hashing: a module is recompiled when its
source or any of its dependencies' public interfaces change. The cache lives in
`.nyx-cache/` and is keyed by compiler version, target, and flags. A full
rebuild is always available with `--force`.

**Why.** Module-level granularity is simple and gets most of the benefit.
Query-based incremental compilation (Salsa-style) is the right long-term
answer and the wrong v0 answer.

**Open sub-questions.** Is the cache safe to share between machines (content
hashes only, no timestamps)? (Proposal: yes.)

### D-CMP-8 — Implementation language and bootstrap

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** The compiler is written in OCaml and stays that way for 1.0. A
self-hosted compiler comes later, framed as a real-world scale, diagnostics,
and stdlib ergonomics benchmark rather than a Turing-completeness check (D-VIS-1,
Q-VIS-8) — not as a mandate. No language feature is added solely to make
self-hosting easier.

**Why.** Self-hosting is a milestone, not a feature. Committing to it early
constrains the language design to what the compiler needs, which is the tail
wagging the dog.

**Amendments.**
1. Host-OS portability is required in the OCaml codebase: because nyx targets
   `x86_64-windows-msvc` alongside Linux (D-CMP-5), the OCaml compiler avoids
   Unix-only module assumptions, hardcoded `/` paths, or POSIX-only shell
   invocations when spawning LLVM tools and linkers.
2. The OCaml compiler adheres to D-CMP-3's pinned LLVM interface (preferring
   textual `.ll` or pinned bindings that don't complicate opam/CI builds). While
   the compiler stays in OCaml through 1.0, `std`, test suites, and small CLI
   utilities are written in nyx to dogfood ergonomics.

## Open questions

- **Q-CMP-1** (Closed 2026-12-20) Backend choice (D-CMP-3). LLVM is the v0.1
  backend; internal HIR/MIR feeds lowering.
- **Q-CMP-2** (Closed 2026-12-20) Front end is hand-written recursive-descent parser
  generated from the grammar file? (Proposal: hand-written for error quality,
  with the grammar file used for tests and documentation.)
- **Q-CMP-3** How is the module graph loaded — eagerly at build start, or
  lazily as imports are resolved?
- **Q-CMP-4** Are there compiler plugins or procedural macros? (Proposal: no;
  compile-time evaluation covers the use cases.)
- **Q-CMP-5** What is the minimum OCaml version and dependency set? (Proposal:
  OCaml 5.x, `dune`, and as few opam packages as possible.)
- **Q-CMP-6** Is there a separate `nyx check` mode that only typechecks, for
  editors and CI?

## Cross-references

- Type checking rules: [02 Types](02-types.md).
- Safety checks that optimization must preserve: [16 Safety](16-safety.md).
- Debug info and the debugger: [14 Tooling](14-tooling.md).
- Build configuration: [08 Modules](08-modules-and-packages.md).
- Grammar source of truth: [18 Specification](18-specification-and-ecosystem.md).
