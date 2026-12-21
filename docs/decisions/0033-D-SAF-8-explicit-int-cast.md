# D-SAF-8 — Explicit Integer Conversion with @int_cast(x)

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Lossy, narrowing, or sign-changing integer conversions can silently corrupt data. Nyx needs a consistent mechanism for integer conversions that preserves safety.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Explicit @int_cast(x) with default traps** (proposed) | Lossy/narrowing/sign-changing conversions require explicit `@int_cast(x)` and trap on overflow/underflow by default. Lossless widening coerces cleanly; silent truncation/wrapping requires explicit builtins. | Prevents silent data corruption; preserves failure cause; consistent with explicit error handling. | More verbose at call sites for intentional narrowing. |
| **B — Implicit lossy conversions** | Narrowing conversions happen silently. | Less verbose. | Silent truncation/wrapping causes hard-to-debug data corruption. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Lossy/narrowing/sign-changing conversions require explicit `@int_cast(x)` and trap on overflow/underflow by default. Lossless widening conversions coerce cleanly; silent truncation or wrapping requires explicit `@truncate(x)` / wrapping arithmetic builtins.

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

- **Q-SAF-2 — Default integer conversions:** Resolved — explicit `@int_cast(x)` required; traps on overflow/underflow by default.

**Note:** All open sub-questions are now resolved.