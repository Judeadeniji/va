# D-CMP-3 — Backend

**Status:** Accepted (user-ratified 2026-12-21, amended — standalone / C- and `libc`-free)
**Note:** Previously marked Accepted (2026-12-20, user override); reset to Proposed pending re-ratification, then re-ratified with amendments: LLVM 23.1.x, textual `.ll` + `lld`, and a standalone C/`libc`-free toolchain and runtime.
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

The choice of code-generation backend for Nyx v0.1 is a foundational decision that
affects compilation time, optimization quality, debug info, target support, and
long-term maintenance burden. After the QBE proposal was the default under
D-CMP-2 (custom SSA IR with QBE as the intermediate IR), a user override was
raised to select LLVM as the v0.1 backend instead, pinned to a single major.minor
release for the v0.1 cycle.

The existing design (D-CMP-2) uses a custom SSA-based IR with explicit basic
blocks, typed values, and no implicit memory model beyond loads and stores. This
IR feeds the backend. The question is not whether to have a custom IR — that is
already accepted — but which back-end to emit from it for v0.1.

## Options considered

1. **Emit C, compile with `cc`.**
   - *Pros:* Fastest to a working binary; no external OCaml dependency; portable
     for free; C compiler available everywhere.
   - *Cons:* Inherits C's UB and its optimizer; poor debug info; limits language
     features that C cannot express; every target needs a C FFI or port; teaches
     the wrong lessons about UB and diagnostics for a systems language.

2. **Emit QBE IL, compile with QBE.**
   - *Pros:* Small backend, real optimizer, textual output is testable; QBE is
     a well-designed IR that preserves high-level constructs; small project with
     limited but sufficient target support for v0.1.
   - *Cons:* QBE is a separate project with its own release cycle; target support
     may lag; textual output requires an extra step to machine code.

3. **Direct machine code (x86-64 first).**
   - *Pros:* Full control, best debug info, no external dependency beyond the
     OS assembler/linker.
   - *Cons:* Most work per target; every target is a project; no reusable
     optimizer; debug info must be built from scratch; not portable.

4. **LLVM via bindings (the chosen option).**
   - *Pros:* Best optimization and target support; mature debug info (DWARF);
     pinned major.minor release possible; the industry standard for systems
     language backends; extensive tooling (llvm-config, lit tests, etc.).
   - *Cons:* Heavy dependency; OCaml bindings are awkward; CI and dev setup
     complexity; upgrade path requires explicit migration commits; not "from day
     1" portable in the way C or QBE are.

## Decision

**Accepted (user-ratified 2026-12-21, amended).** Nyx v0.1 is a standalone,
**C/`libc`-free** compiler that emits code through **LLVM** (pinned to
**LLVM 23.1.x**) until the native backend (targeted for **1.x**) reaches
stability. Codegen is fed by Nyx's custom HIR/MIR pipeline (D-CMP-2), which
enforces language-level invariants — exhaustiveness, flow-sensitive narrowing,
error-union flow, explicit conversions, and bounds/liveness — resolved before
LLVM emission. MIR is structured for the language's semantics and testability,
not as a backend-neutral pass-through shim.

**Roadmap and platform caveat.** LLVM is the v0.1 backend; a native backend is
a stated 1.x goal. On macOS and Windows, even "libc-free" programs bind to OS
kernel interfaces (system libraries), because raw syscalls are not stable there.

**Toolchain & Pinning Rules.**
- **LLVM pinning:** v0.1 pins a single LLVM major/minor series (**LLVM 23.1.x**).
  Upgrades require explicit migration commits accompanied by full IR and ABI
  test-suite verification.
- **Emission boundary (textual `.ll`):** The OCaml compiler emits textual LLVM
  IR (`.ll`) directly rather than linking against `libLLVM` C bindings. Emitted
  `.ll` modules are verified in CI via `opt -passes=verify` (or `llvm-as`), and
  supported target triples are gated on passing ABI and `datalayout` golden
  fixtures.
- **FFI & layout ownership:** MIR-to-LLVM lowering explicitly owns target
  `datalayout` strings, aggregate calling conventions (register passing,
  coercion, and `sret` across SysV AMD64, AAPCS64, and Win64), and
  Nyx-to-OS/C-FFI pointer conversions.

**Standalone toolchain & C/`libc`-free runtime.**
- **Zero C toolchain dependency:** Nyx compiles `.ll` to object files via `llc`
  and links executables directly with `lld` (`ld.lld`, `ld64.lld`, `lld-link`) —
  never invoking `clang`, `gcc`, or MSVC as a linker driver.
- **Zero `libc` dependency:** Nyx owns its program entry point (`_start` /
  `WinMainCRTStartup`), stack/TLS setup, allocator, and runtime primitives. Nyx
  never links `crt1.o`, `libc`, `msvcrt`, or `ucrt` by default.
- **OS kernel boundary:** On Linux, Nyx emits standalone static executables
  using direct kernel syscalls with zero dynamic library dependencies. On macOS
  (`libSystem` kernel interface) and Windows (`ntdll.dll`/`kernel32.dll` via
  minimal `.def` import stubs, requiring no Windows SDK), Nyx binds directly to
  the OS kernel entry points without any C runtime. C ABI/FFI linkage is strictly
  opt-in per project.

**Explicit UB & Invariant Containment.**
- **No undefined / no NaN:** Lowering must emit explicit runtime checks or
  deterministic traps for bounds, integer overflow, division/modulo by zero, and
  non-finite float operations rather than relying on unguarded IEEE/LLVM
  defaults.
- **Strict IR attributes:** Emit explicit value/non-null/no-alias contracts where
  verified by the frontend; speculative UB flags (`nsw`, `nuw`, `exact`,
  `fast-math`) are forbidden unless proven sound for the source construct.
- **No silent poison propagation:** Treat LLVM `poison` and `undef` as forbidden
  in generated code; uninitialized values are rejected before lowering.

**Why.** Establishes Nyx as a true standalone language from day one with zero C
runtime coupling, while leveraging LLVM + `lld` for mature optimization,
DWARF/PDB debug info, and cross-target linking until the 1.x native backend and
native linker mature. Textual `.ll` avoids brittle OCaml-to-`libLLVM` FFI
coupling. Separating semantic/safety checks into a clean HIR/MIR layer pays the
LLVM lowering, ABI, and pinning cost once.

## Consequences

- **Easier:** Mature optimization passes, broad target coverage (including
  Windows, macOS, Android, embedded), and professional debug info (DWARF/PDB)
  are available immediately; the compiler benefits from decades of LLVM
  investment; no `libc` or C toolchain coupling in the default toolchain.
- **Harder:** Nyx must maintain its own startup runtime, allocator, and per-OS
  syscall/kernel bindings in v0.1, alongside a pinned `llvm` + `lld` toolchain
  footprint. The pinned version rule adds an upgrade path obligation; OCaml
  binding concerns are avoided by textual `.ll`, but IR verification and ABI
  fixtures become CI obligations.
- **Foreclosed:** QBE and C-emission backends are foreclosed for v0.1 (though
  the IR remains emit-able in principle); direct x86-64 machine code emission is
  deferred to the 1.x native backend.
- **Updates needed:** `12-compilation.md` D-CMP-3 section updated (completed);
  `docs/README.md` settled table row updated (completed 2026-12-21); Q-CMP-1
  marked closed. D-CMP-2's QBE-IR amendment is superseded by this ruling and
  must be updated when D-CMP-2 is reviewed.

## Open questions

- Q-CMP-2: Front end hand-written vs. generated (proposal: hand-written for
  error quality, grammar used for tests and docs) — open.
- Q-CMP-3: Module graph loading — eager vs. lazy (proposal: eager at build
  start) — open.
- Q-CMP-4: Compiler plugins or procedural macros? (proposal: no; compile-time
  evaluation covers the use cases) — open.
- Q-CMP-5: Minimum OCaml version and dependency set (proposal: OCaml 5.x,
  `dune`, as few opam packages as possible) — open.
- Q-CMP-6: Separate `nyx check` mode for editors and CI — open.

## References

- D-CMP-1 — Stages (accepted 2026-12-20)
- D-CMP-2 — Intermediate representation (proposed; QBE-IR amendment superseded by this decision)
- D-CMP-4 through D-CMP-8 — Optimization, cross-compilation, incremental
  builds, implementation language (all accepted)
- Q-CMP-1 through Q-CMP-6 — Open questions in 12-compilation.md
- 00-vision.md — Pillars and non-goals
- 02-types.md — Type system constraints
- 16-safety.md — Safety checks that optimization must preserve