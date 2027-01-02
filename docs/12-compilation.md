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
`va check` can stop after typecheck and `va dump --mir` can stop after lower.

**Why.** Staged compilation enables incremental checks, IR dumping, and
modular optimization without forcing the full pipeline on every invocation.

**Alternatives.** A single-pass compiler. Rejected: staged pipeline provides
better tooling and separate compilation guarantees.

### D-CMP-2 — Intermediate representation

**Accepted (Amended)**  

**Decisions:**  
- VA lowers typed HIR into a custom, UB-free **SSA-based Mid-level IR (MIR)** with explicit basic blocks, typed values, explicit `defer`/unwind control-flow edges, and no implicit memory model beyond explicit loads and stores—before lowering MIR to LLVM 23.1.x textual `.ll` (`D-CMP-3`).  
- A deterministic textual dump is exposed for compiler tests and `va dump --mir`.  

**The rules it pins:**  
- **Custom SSA MIR between HIR and LLVM (`D-CMP-3`):**  
  - Frontend passes lower AST → typed HIR (performing name resolution, typechecking, and Level-2 `builtin` constant-folded branch pruning) → **VA SSA MIR** → LLVM 23.1.x textual `.ll` (`D-CMP-3`).  
  - MIR is strictly SSA with explicit basic blocks, explicit block parameters or phi nodes, typed values, and explicit load/store memory operations.  
- **High-level semantic & safety passes hosted on MIR (`D-CTL-9` / `D-MEM-14` / `D-ERR-13` / `D-SAF-12`):**  
  - `D-CTL-9` flow analysis, `D-MEM-14` lexical/call-frame escape verification, `D-ERR-13` `defer` LIFO unwinding edge insertion, and runtime safety-check lowering (`D-SAF-12`) run on VA MIR before target code generation.  
  - MIR represents `unreachable` (`D-CTL-8`) and checked arithmetic/bounds operations as explicit trap-capable operations rather than LLVM UB flags, ensuring MIR→LLVM lowering never emits LLVM `unreachable`, `poison`, `undef`, `nsw`, `nuw`, or `fast-math` (`D-CMP-3`).  
- **Deterministic textual dump (`va dump --mir`):**  
  - MIR has a canonical, human-readable textual format emitted by `va dump --mir` and used for golden compiler/optimizer snapshot tests independent of LLVM IR formatting changes.  

**Options considered:**  
- **Option A (Selected — Amended):** Custom VA SSA MIR feeding LLVM 23.1.x textual `.ll` (`D-CMP-3`) with `va dump --mir`.  
- **Option B:** Use QBE as the intermediate representation for `v0.1` *(Rejected — we use LLVM 23.1.x, not QBE, per `D-CMP-3`)*.  
- **Option C:** Lower HIR directly to LLVM IR with no custom MIR *(Rejected — entangles `D-CTL-9` flow analysis, `D-MEM-14` escape checking, `defer` unwind edge construction, and `D-CMP-3` UB-free lowering with LLVM IR generation)*.  

**Reconciliations:** Aligns `docs/12-compilation.md` (`D-CMP-2`) with `D-CMP-3` (LLVM 23.1.x backend and forbidden LLVM UB attributes), `D-CTL-8` (`unreachable` lowering), `D-CTL-9` (flow analysis), `D-MEM-14` (frame escape checking), `D-ERR-13` (`defer` unwind edge construction), and `D-SAF-12` (checked operations panic; manual allocator ownership is a contract and the no-UB promise is not yet met, decision 0081).  

### D-CMP-3 — Backend

**Accepted (user-ratified 2026-12-21, amended — standalone / C- and `libc`-free).** VA v0.1 is a standalone, **C/`libc`-free** compiler that emits code through **LLVM** (pinned to **LLVM 23.1.x**) until the native backend (targeted for **1.x**) reaches stability. Codegen is fed by VA's custom HIR/MIR pipeline (D-CMP-2), which enforces language-level invariants — exhaustiveness, flow-sensitive narrowing, error-union flow, explicit conversions, and bounds/liveness — and is not a backend-neutral pass-through shim.

**Toolchain & pinning rules.**
- **LLVM pinning:** v0.1 pins a single LLVM major/minor series (**LLVM 23.1.x**). Upgrades require explicit migration commits accompanied by full IR and ABI test-suite verification.
- **Emission boundary (textual `.ll`):** The OCaml compiler emits textual LLVM IR (`.ll`) directly rather than linking against `libLLVM` C bindings. Emitted `.ll` modules are verified in CI via `opt -passes=verify` (or `llvm-as`), and supported target triples are gated on passing ABI and `datalayout` golden fixtures.
- **ABI ownership:** MIR-to-LLVM lowering explicitly owns target `datalayout` strings, aggregate calling conventions (register passing, coercion, and `sret` across SysV AMD64, AAPCS64, and Win64), and VA-to-OS/C-FFI pointer conversions.

**Standalone toolchain & C/`libc`-free runtime.**
- **Zero C toolchain dependency:** VA compiles `.ll` to object files via `llc` and links executables directly with `lld` (`ld.lld`, `ld64.lld`, `lld-link`) — never invoking `clang`, `gcc`, or MSVC as a linker driver.
- **Zero `libc` dependency:** VA owns its program entry point (`_start` / `WinMainCRTStartup`), stack/TLS setup, allocator, and runtime primitives. VA never links `crt1.o`, `libc`, `msvcrt`, or `ucrt` by default.
- **OS kernel boundary:** On Linux, VA emits standalone static executables using direct kernel syscalls with zero dynamic library dependencies. On macOS (`libSystem` kernel interface) and Windows (`ntdll.dll`/`kernel32.dll` via minimal `.def` import stubs, requiring no Windows SDK), VA binds directly to the OS kernel entry points without any C runtime. C ABI/FFI linkage is strictly opt-in per project.

**UB containment.**
- Explicit runtime checks and deterministic traps for bounds, integer overflow, division/modulo by zero, and non-finite floats.
- Speculative UB flags (`nsw`, `nuw`, `exact`, `fast-math`) are forbidden; LLVM `poison` and `undef` are forbidden; uninitialized values are rejected before lowering.

**Why.** Establishes VA as a true standalone language from day one with zero C runtime coupling, while leveraging LLVM + `lld` for mature optimization, DWARF/PDB debug info, and cross-target linking until the 1.x native backend and native linker mature. Textual `.ll` avoids brittle OCaml-to-`libLLVM` FFI coupling. Separating semantic/safety checks into a clean HIR/MIR layer pays the LLVM lowering, ABI, and pinning cost once.

### D-CMP-4 — Optimization levels

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `-O0` (no optimization, debug info on), `-O1`, `-O2`
(default for release), `-O3` (aggressive), `-Os` (size). The level selects a pass
pipeline; it does not change program semantics.

**Why.** Levels are a familiar interface, and users will ask for them whether
or not they exist.

### D-CMP-5 — Cross-compilation

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Targets are named `<arch>-<os>[-<abi>]` (`x86_64-linux`,
`x86_64-linux-gnu`, `x86_64-windows-msvc`, `wasm32-wasi`); the
canonical name always includes the ABI, as in `x86_64-linux-none`. `va build --target` selects one.
The standard library is compiled per target from source; there are no prebuilt
target libraries in v0.

**Cross-platform from day 1 (D-VIS-8).** The front end, type checker, and IR
have no target-dependent rules. Target specifics — pointer width, alignment,
endianness, calling convention, platform layer — live in a target description
that codegen and `std` read. Linux/x86-64 is the first target brought up, not a
special case in the compiler.

**Linker sub-question resolved.** `va build` invokes a target-matched linker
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

**Targets and ABI (decision 0079).** A target is `<arch>-<os>` or
`<arch>-<os>-<abi>`, where the OS is one of linux, macos, windows,
freebsd, wasi, or freestanding and the ABI is one of `gnu`, `musl`,
`msvc`, or `none`. No libc by default, libc opt-in: the Linux default
ABI is `none` (LLVM triple `x86_64-unknown-linux`, no libc linked, and
a default Linux build depending on libc is a bug), with `gnu` and
`musl` explicit. macOS, FreeBSD, WASI, and freestanding default to
`none`; on macOS `libSystem` is the OS interface only, not a libc
dependence. Windows defaults to `none` too: `va_start` entry,
`kernel32` only, no CRT. Selecting `msvc` is the explicit CRT
opt-in and links `ucrt.lib`. Dead-branch pruning follows decision
0079 D3: a branch skips type checking only when target facts alone
prove it dead, mixed conditions treat non-target parts as unknown,
and constant-flag or `builtin.optimize` branches are checked and
then removed. Top-level `if` selects imports, types, and externs. The facts are
exposed as `builtin.os`, `builtin.arch`, `builtin.abi`,
`builtin.endian`, `builtin.ptr_bits`, `builtin.simd_bits`, `builtin.optimize`,
`builtin.compiler_version`, and `builtin.target_name`, are closed and
per compilation, and are not user-settable. `va dump --builtin` prints
them for the selected target and mode.

**Why.** Minimum cross-platform support from day 1 without forcing prebuilt
libraries. Separates target-specific concerns into a target description layer.

### D-CMP-6 — Build modes

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Three modes selected by distinct flags. The language fact is `builtin.optimize` (`builtin.Optimize`); there is no `builtin.mode`, though the `--mode` flag keeps its name (decision 0079, D2):

| Mode | Flags | Safety checks | Debug info |
| --- | --- | --- | --- |
| debug | (default) | all on | yes |
| release-safe | `--release-safe` | all on | optional |
| release-fast | `--release-fast` | all on; `debug_assert` stripped (decision 0091) | no |
| release-small | `--release-small` | all on | no |

**Why.** The three-way split between "safe", "fast", and "small" is the
minimum that covers real use. A single `--release` flag forces users to choose
between correctness checks and performance, which is the wrong trade to force.

### D-CMP-7 — Incremental builds

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Per-module content hashing: a module is recompiled when its
source or any of its dependencies' public interfaces change. The cache lives in
`.va-cache/` and is keyed by compiler version, target, and flags. A full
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
1. Host-OS portability is required in the OCaml codebase: because va targets
   `x86_64-windows-msvc` alongside Linux (D-CMP-5), the OCaml compiler avoids
   Unix-only module assumptions, hardcoded `/` paths, or POSIX-only shell
   invocations when spawning LLVM tools and linkers.
2. The OCaml compiler adheres to D-CMP-3's pinned LLVM interface (textual
   `.ll`, no `libLLVM` bindings). While
   the compiler stays in OCaml through 1.0, `std`, test suites, and small CLI
   utilities are written in va to dogfood ergonomics.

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
- **Q-CMP-6** Is there a separate `va check` mode that only typechecks, for
  editors and CI?

## Cross-references

- Type checking rules: [02 Types](02-types.md).
- Safety checks that optimization must preserve: [16 Safety](16-safety.md).
- Debug info and the debugger: [14 Tooling](14-tooling.md).
- Build configuration: [08 Modules](08-modules-and-packages.md).
- Grammar source of truth: [18 Specification](18-specification-and-ecosystem.md).
