# D-SAF-9 — Stack Overflow Checks via LLVM Stack Probes

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Large stack frames in safe code can jump past OS guard pages into adjacent memory, violating the soundness guarantee. Stack overflow detection is needed across hosted and freestanding targets.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — LLVM stack probes + guard pages** (proposed) | LLVM `probe-stack` emits sequential page touches; OS guard pages on hosted targets; opt-in explicit stack-depth/bound checks on MMU-less no_std targets. | Guarantees sequential page touches and deterministic traps across Linux and Windows; matches D-CMP-5 target description. | Slight runtime overhead on every function entry; opt-in checks on embedded targets. |
| **B — No stack overflow checks** | Rely on OS guard pages alone. | Zero runtime overhead. | A large stack frame can skip past guard pages into adjacent memory (UB in safe code). |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** LLVM stack probes (`probe-stack`) plus OS guard pages on hosted targets; opt-in explicit stack-depth/bound checks on MMU-less no_std targets. Stack probes guarantee sequential page touches and deterministic traps across Linux and Windows.

## Why

- Without stack probes, safe code could violate Q-SAF-1 by jumping past guard pages.
- Provides deterministic stack overflow traps rather than silent memory corruption.

## Consequences

- **Easier:** Deterministic stack overflow behavior across hosted targets.
- **Harder:** Slight runtime overhead on function entry; embedded targets need opt-in checks.

## Open questions

- None. Q-SAF-3 is closed by this decision.

## Open sub-questions (resolved)

- **Q-SAF-3 — Stack-overflow checks:** Resolved — LLVM stack probes + guard pages on hosted; opt-in explicit checks on no_std.

**Note:** All open sub-questions are now resolved.