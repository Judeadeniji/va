# D-FUN-10 — self by Value Allowed with Lint

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

The language must decide whether `self` by value is ever allowed as a receiver type, and what it means for non-`Copy` structs.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Allowed with copy + lint** (proposed) | `self` by value receives a copy of the receiver; consistent with Q-MEM-1/D-MEM-9 (values are plain copied data, no affine moves); optional lint (L0xxx) when by-value receiver exceeds 4 machine words. | Fast and alias-free for small value types (integers, handles, slices, 2D vectors); no pointer indirection; consistent with copy-by-value semantics. | Large structs copied on every method call; lint needed to catch accidental expensive copies. |
| **B — `self` by reference only** | Disallow by-value receivers; require `*self` or `&self`. | No accidental large copies; explicit about indirection. | More verbose for small value types; pointer indirection for simple methods; less ergonomic for value-like types. |
| **C — `self` by value always moves** | `self` by value consumes/moves the receiver (affine semantics). | No copy cost; explicit ownership transfer. | Requires affine type system and borrow checker; contradicts Q-MEM-1/D-MEM-9 (no move keyword, no affine semantics). |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Allowed; `self` by value receives a copy of the receiver (consistent with Q-MEM-1 / D-MEM-9: values are plain copied data, no affine moves). Add an optional lint (L0xxx) when a by-value receiver exceeds 4 machine words.

## Why

- Makes methods on small value types fast and alias-free without pointer indirection
- Consistent with Nyx's copy-by-value semantics (no affine moves)
- Lint catches accidental large copies early without blocking valid patterns

## Consequences

- **Easier:** Fast methods on value types; no pointer indirection for simple cases
- **Harder:** Large structs copied on each call; lint needed to prevent accidental performance issues

## Open questions

- None. Q-FUN-5 is closed by this decision.

**Note:** All open sub-questions are now resolved.