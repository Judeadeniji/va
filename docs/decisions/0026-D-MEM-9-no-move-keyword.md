# D-MEM-9 — No Move Keyword / Affine Move Semantics

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20; amended 2026-12-21 by D-CTL-9)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

VA avoids hidden control flow and RAII-style destructor semantics. Without destructors, a `move` keyword or affine type system would add annotation ceremony without providing automatic cleanup guarantees. Values are plain data copied by value, and closures capture explicitly.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — No move keyword** (proposed) | Values copied by value; explicit closure capture; single-owner transfer at API boundaries via debug-poisoned handles. | Minimal language surface; consistent with "no hidden control flow" and "errors as values"; no RAII needed since there are no destructors. | Requires callers to manage ownership transfer explicitly at API boundaries. |
| **B — Move keyword / affine semantics** | Rust-style `move` ownership transfers, borrow checker, lifetimes. | Strong compile-time guarantees of no use-after-free. | Massive complexity increase; requires borrow checker, lifetime elision, destructors; contradicts VA's "fewest footguns" and "no RAII" principles. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** No `move` keyword and no Rust-style affine move semantics. Values are plain data copied by value; closures capture explicitly without move inference. Single-owner transfer is handled at API boundaries (or debug-poisoned handles) rather than a language-level affine type system.

**Amended 2026-12-21: see D-CTL-9. `JoinHandle(T)` and `CancelSource` are the non-copyable, must-consume types in v0.1.**

## Why

- Aligns with VA's principle of no hidden control flow and no RAII.
- Keeps the type system minimal (TypeScript minus generics).
- Without destructors, a move keyword would not enable automatic cleanup, so its only benefit would be static use-after-free prevention — which VA instead targets via explicit allocators and debug poisoning.

## Consequences

- **Easier:** Minimal type system, no borrow checker or lifetime machinery.
- **Harder:** Callers must be disciplined about ownership transfer at API boundaries; use-after-free in user code is a programmer error caught by debug poisoning, not a compile-time error.

## Open questions

- None. Q-MEM-1 is closed by this decision.

## Open sub-questions (resolved)

- **Q-MEM-1 — Ownership / move keyword:** Resolved — no move keyword, no affine semantics.

**Note:** All open sub-questions are now resolved.