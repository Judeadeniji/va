# D-CMP-8 — Implementation language and bootstrap

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

The compiler's implementation language is OCaml for v1.0, and the decision of when
(and whether) to self-host has implications for both compiler development velocity
and language ergonomics. This decision locks the language-as-implementation-choice
while deferring self-hosting as a post-v1.0 benchmark rather than a v0 prerequisite.

## Options considered

1. **OCaml through 1.0, self-hosted later.** The compiler is written in OCaml
   and stays that way for 1.0; a self-hosted compiler arrives post-1.0 as a
   milestone benchmark, not a mandate. No language feature is added solely to
   enable self-hosting.
   - *Pros:* High development velocity; ADTs, exhaustive pattern matching, fast
     incremental builds, and clean AST/HIR/MIR transformations keep compiler
     development bug-resistant; no premature warping of language ergonomics.
   - *Cons:* OCaml dependency persists through v1.0; self-hosting not available
     until after 1.0.

2. **Self-hosted compiler from the start.** The compiler compiles itself
   immediately, and the language is designed from day 1 to support its own
   compilation. Rejected: this is the classic trap of warping language ergonomics
   and the stdlib around compiler-writer workloads before real user workloads are
   tested; the resulting language often has hidden footguns that only surface
   when real users adopt it.

3. **Different host language.** Use Rust, Go, or another systems language as the
   compiler host. Rejected: switching host languages mid-stream adds unnecessary
   complexity; OCaml is well-suited to the task (ADTs, pattern matching, incremental
   builds) and the team has existing expertise.

## Decision

**OCaml through 1.0, self-hosted later.** The compiler is written in OCaml and
stays that way for 1.0. A self-hosted compiler comes later, framed as a real-world
scale, diagnostics, and stdlib ergonomics benchmark rather than a Turing-completeness
check (D-VIS-1, Q-VIS-8) — not as a mandate. No language feature is added solely
to make self-hosting easier.

**Amendments.**
1. **Host-OS portability.** The OCaml compiler avoids Unix-only module assumptions,
   hardcoded `/` paths, or POSIX-only shell invocations when spawning LLVM tools
   and linkers. Because nyx targets `x86_64-windows-msvc` alongside Linux
   (D-CMP-5), the codebase must be portable across both host OSes.
2. **LLVM boundary and dogfooding.** The OCaml compiler adheres to D-CMP-3's
   pinned LLVM interface (preferring textual `.ll` or pinned bindings that don't
   complicate opam/CI builds). While the compiler stays in OCaml through 1.0,
   `std`, test suites, and small CLI utilities are written in nyx to dogfood
   ergonomics.

**Why.** Self-hosting is a milestone, not a feature. Committing to it early
constrains the language design to what the compiler needs, which is the tail
wagging the dog. OCaml gives us high development velocity and bug-resistant
transformations without premature constraints.

## Consequences

- **Easier:** OCaml's ADTs and pattern matching keep compiler development
  manageable; no self-hosting pressure on v0/1.0 feature decisions.
- **Harder:** OCaml dependency persists through v1.0; OCaml codebase must be
  host-OS portable (avoid Unix-only assumptions) to support cross-compilation
  to `x86_64-windows-msvc`.
- **Foreclosed:** No self-hosting-driven feature creep; no language features
  added solely for compiler-writer ergonomics.
- **Updates needed:** `12-compilation.md` D-CMP-8 section updated (completed);
  `0007-D-CMP-8-implementation-language.md` created; `README.md` row added.

## Open questions

- Q-CMP-8: Separate `nyx check` mode? (proposal: open) — open.