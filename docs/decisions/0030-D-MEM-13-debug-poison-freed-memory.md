# D-MEM-13 — Debug Poisoning of Freed Memory

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Use-after-free bugs are silent in release builds but should fail loudly in debug builds. Nyx needs a deterministic mechanism to catch dangling slice/pointer access after free.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Debug poisoning** (proposed) | Debug builds overwrite freed memory (0xAA / 0xDD) and invalidate allocation metadata/generations. | Dangling slices/pointers fail loudly on read/write or double-free rather than silently reading stale bytes. | Only catches bugs in debug builds; release builds rely on explicit discipline. |
| **B — No poisoning** | Freed memory is left untouched. | Zero runtime overhead in debug. | Use-after-free is silent and nondeterministic. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Debug builds poison freed memory (0xAA / 0xDD) and invalidate allocation metadata/generations. Overwriting freed buffers guarantees dangling slices or pointers fail loudly on read/write or double-free rather than silently reading stale bytes from an unrecycled page.

## Why

- Makes use-after-free deterministic and loud in debug builds.
- Consistent with Nyx's bias toward catching errors early and loudly.

## Consequences

- **Easier:** Debug builds catch dangling references reliably.
- **Harder:** Slight debug-build runtime overhead for poisoning.

## Open questions

- None. Q-MEM-5 is closed by this decision.

## Open sub-questions (resolved)

- **Q-MEM-5 — Freed buffer behavior in debug:** Resolved — poison freed memory in debug builds.

**Note:** All open sub-questions are now resolved.