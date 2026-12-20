# D-SAF-8 — Explicit Integer Conversion with @intCast

**Status:** Accepted (2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Lossy, narrowing, or sign-changing integer conversions can silently corrupt data. Nyx needs a consistent mechanism for integer conversions that preserves safety.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Explicit @intCast with default traps** (proposed) | Lossy/narrowing/sign-changing conversions require explicit `@intCast` and trap on overflow/underflow by default. Lossless widening coerces cleanly; silent truncation/wrapping requires explicit builtins. | Prevents silent data corruption; preserves failure cause; consistent with explicit error handling. | More verbose at call sites for intentional narrowing. |
| **B — Implicit lossy conversions** | Narrowing conversions happen silently. | Less verbose. | Silent truncation/wrapping causes hard-to-debug data corruption. |

## Decision

**Accepted (2026-12-20).** Lossy/narrowing/sign-changing conversions require explicit `@intCast` and trap on overflow/underflow by default. Lossless widening conversions coerce cleanly; silent truncation or wrapping requires explicit `@truncate` / wrapping arithmetic builtins.

## Why

- Prevents silent data corruption from lossy conversions.
- Consistent with Nyx's "errors as values" and "explicit" design principles.
- Aligns with D-DIA-1 and D-ECO-1.

## Consequences

- **Easier:** Predictable integer semantics; no silent truncation bugs.
- **Harder:** More verbose call sites for intentional narrowing/wrapping conversions.

## Open questions

- None. Q-SAF-2 is closed by this decision.

## Open sub-questions (resolved)

- **Q-SAF-2 — Default integer conversions:** Resolved — explicit `@intCast` required; traps on overflow/underflow by default.

**Note:** All open sub-questions are now resolved.