# D-MEM-14 — Lexical Frame Regions and Compile-Time Escape Analysis

**Status:** Accepted (user-ratified 2026-12-21, rewritten — replaces manual `Region.init` draft)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Nyx's strict non-RAII rule forbids hidden destructor calls on scope exit, and manual region structs (`Region.init` / `defer r.deinit()`) push lifetime management onto every user. Most temporary data — fixed-size locals and dynamically sized scratch buffers — lives only for the duration of a call or lexical block and can be reclaimed in $O(1)$ without destructors. The remaining question is how to prevent references to that memory from escaping its frame.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Lexical/call-frame regions + compile-time escape analysis** (selected) | Fixed locals live on the hardware stack; dynamically sized frame-local allocations use escape-checked frame bump-arenas. Compile-time escape analysis rejects any reference that outlives its origin frame. | Near-zero-overhead allocation and $O(1)$ destructor-free reclamation; dangling references to local frame memory rejected statically; preserves non-RAII. | Requires lifetime/provenance tracking across HIR/MIR, including escaping vs. non-escaping parameters; no implicit heap promotion of escaping locals. |
| **B — Manual explicit regions via `defer`** (previous draft, replaced) | Regions are explicit values: `var r = Region.init(backing); defer r.deinit()`, with escape checks. | Explicit and predictable; no hidden control flow. | Manual lifetime management everywhere; duplicates what the call stack and frame arenas already provide for frame-scoped data. |
| **C — Implicit lexical regions freed at scope exit** | Compiler-managed regions freed automatically at scope exit. | Zero annotation overhead. | Violates Nyx's non-RAII rule — hidden destructor calls on scope exit. |

## Decision

**Accepted (user-ratified 2026-12-21, rewritten).** Nyx uses **compiler-managed lexical and call-frame regions** paired with **compile-time escape analysis** as its primary fast-path memory model. Functions and lexical blocks define **frames** backed by the **hardware call stack** (for fixed-size locals) and **escape-checked frame bump-arenas** (for dynamically sized frame-scoped allocations). Frame memory is discarded in **$O(1)$** on scope/call exit with **no destructors**. Data that must outlive a frame must either be **written into caller-provided memory** or **allocated through an explicit allocator**.

### Rules

- **Frame storage model:**
  - **Hardware stack:** Fixed-size local bindings live in the function's hardware stack frame.
  - **Frame bump-arenas:** Dynamically sized frame-local allocations (e.g., runtime-sized slices or scratch buffers bounded to a scope) are allocated from an escape-checked frame bump-arena associated with the active frame.
- **$O(1)$ destructor-free reclamation (non-RAII preserved):** Exiting a lexical scope or function reclaims the frame in $O(1)$ by resetting the stack/arena pointer. Frame exit never invokes per-object destructors (`Drop`), keeping control flow explicit and upholding Nyx's non-RAII rule.
- **Compile-time escape analysis (HIR/MIR):**
  - Every pointer and slice carries the lexical/call-frame region depth of its origin in HIR/MIR.
  - The compiler rejects any return value, assignment to an outer-frame variable, write through an out-pointer, global store, or closure capture where a reference's origin frame has a shorter lifetime than its destination.
  - Passing frame-local references *downward* into callee parameters is permitted when the parameter is non-escaping (does not outlive the call).
- **Outliving a frame (two explicit paths):** When data must survive beyond the current frame, code must explicitly choose one of:
  1. **Caller-provided memory:** Write into an out-parameter, buffer, or slice owned by an enclosing caller frame (verified by escape analysis to outlive the callee).
  2. **Explicit allocator:** Allocate via an explicit allocator interface (general-purpose, page, fixed-buffer, arena, etc.), with deallocation managed explicitly (typically via `defer`).

### Relationship to adjacent decisions

- **D-MEM-7 (`heap` allocators):** Separate mechanism. D-MEM-7 governs explicit heap/backing allocators (including bump arenas) for dynamic lifetimes that outlive lexical frames; D-MEM-14 governs lexical/call-frame regions and frame escape analysis.
- **Q-MEM-6 (closed — final):** Resolved by establishing lexical/call frames as compiler-managed stack/frame-arena regions rather than manual `Region.init` structs.
- **D-SAF-12 (memory safety):** Escape-checked frame pointers and slices are statically guaranteed non-dangling in safe Nyx with zero runtime overhead.

## Why

Delivers near-zero-overhead local and dynamic scratch allocation, eliminates dangling-pointer bugs to local stack/frame memory at compile time, and avoids both GC pauses and hidden RAII destructors.

## Consequences

- **Easier:** Frame-scoped locals and scratch allocations need no explicit cleanup; reclamation is $O(1)$ and destructor-free; escaping frame references are caught statically.
- **Harder:** Requires region/frame lifetime and provenance tracking across HIR/MIR (including function signatures for escaping vs. non-escaping parameters) and prevents implicit heap promotion of escaping locals.
- **Foreclosed:** Manual `Region.init`-style explicit region structs are not the primary model; implicit compiler-managed regions with hidden destructors remain rejected by non-RAII.

## Open questions

- None. Q-MEM-6 is closed by this decision.

## Open sub-questions (resolved)

- **Q-MEM-6 — Lexical regions:** Resolved — compiler-managed lexical/call-frame regions (hardware stack + escape-checked frame bump-arenas), reclaimed in $O(1)$ on scope/call exit with no destructors; escaping data uses caller-provided memory or an explicit allocator.

**Note:** All open sub-questions are now resolved.
