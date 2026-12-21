# D-CMP-3 — Backend

**Status:** Proposed
**Note:** Previously marked Accepted (2026-12-20, user override); reset to Proposed pending re-ratification.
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

**LLVM as the v0.1 code-generation backend**, fed by a clean internal IR pipeline
(HIR/MIR) for typechecking, narrowing, diagnostics, and safety lowering. The
internal IR (HIR/MIR) preserves language-level invariants — exhaustiveness,
union/optional narrowing, error-union control flow, explicit conversions, and
non-RAII liveness/bounds contracts — resolved before LLVM emission. MIR is
structured for the language's semantics and testability, not as an abstract
cross-backend shim.

Proposal (option A, not yet chosen by the user): **Roadmap and platform caveat.** LLVM for v0.1; native backend is a stated 1.x goal; the toolchain is not C-free until then. On macOS and Windows, even "libc-free" programs call system libraries, because raw syscalls aren't stable there.

**Toolchain & Pinning Rules.**
- Pinned major/minor release: CI, developer docs, and compiler tests must pin a
  single LLVM major version (and tested minor/toolchain release) for v0.1; upgrades
  are explicit migration commits, not silent environment drift.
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
- No silent poison propagation: Treat LLVM poison/undef as forbidden in generated
  code; uninitialized values are rejected before lowering.

**Why.** Separates semantic/safety checks into a clean HIR/MIR layer while paying
the LLVM lowering, ABI, and pinning cost once for mature optimization passes,
broader target support, and debug info.

## Consequences

- **Easier:** Mature optimization passes, broad target coverage (including
  Windows, macOS, Android, embedded), and professional debug info (DWARF) are
  available immediately; the compiler benefits from decades of LLVM investment.
- **Harder:** The LLVM dependency increases the build-time and CI complexity; the
  pinned version rule adds an upgrade path obligation; OCaml bindings require
  careful maintenance; the pinning rule means any LLVM upgrade is a conscious
  migration, not an environment drift.
- **Foreclosed:** QBE is not the v0.1 backend (though the IR remains QBE-,
  QBC-, or otherwise emit-able); direct x86-64 machine code emission is deferred;
  emitting C is foreclosed for v0.1 (would require revisiting diagnostics and UB
  strategy).
- **Updates needed:** `12-compilation.md` D-CMP-3 section updated (completed);
  `README.md` settled table row updated (completed 2026-12-20); Q-CMP-1 marked
  closed.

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
- D-CMP-2 — Intermediate representation (accepted 2026-12-20, QBE as IR)
- D-CMP-4 through D-CMP-8 — Optimization, cross-compilation, incremental
  builds, implementation language (all proposed)
- Q-CMP-1 through Q-CMP-6 — Open questions in 12-compilation.md
- 00-vision.md — Pillars and non-goals
- 02-types.md — Type system constraints
- 16-safety.md — Safety checks that optimization must preserve