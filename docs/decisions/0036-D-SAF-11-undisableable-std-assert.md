# D-SAF-11 — Undisableable std assert vs debug_assert

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

The standard library needs two assertion levels: checks that must always be active (soundness guards) and checks that are expensive internal consistency checks (debug only).

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — assert + debug_assert split** (proposed) | `assert` is active in all modes including `release-fast`; `debug_assert` is stripped in `release-fast`. Soundness-critical std checks use `assert`. | Release builds remain sound; expensive O(n) internal checks can be stripped. | `assert` has runtime cost in release builds. |
| **B — Single assert, stripped in release-fast** | One assertion macro, removed in release-fast. | Simpler API; maximum release performance. | Soundness guards disappear in release-fast, breaking Q-SAF-1. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Provide `assert` (active in all modes, including `release-fast`) alongside `debug_assert` (stripped in `release-fast`). Any std check guarding memory safety, slice bounds, UTF-8 validity, or public API contracts uses `assert` so release builds remain sound; `debug_assert` is reserved for expensive O(n) internal consistency checks.

## Why

- Preserves Q-SAF-1 and Q-SAF-4: std remains sound in release-fast.
- Allows expensive internal consistency checks to be stripped where they'd hurt performance.

## Consequences

- **Easier:** Release builds of std remain sound.
- **Harder:** Two assertion APIs to remember; `assert` has release-build runtime cost.

## Open questions

- None. Q-SAF-5 is closed by this decision.

## Open sub-questions (resolved)

- **Q-SAF-5 — Undisableable std assertions:** Resolved — `assert` active in all modes; `debug_assert` stripped in release-fast.

**Note:** All open sub-questions are now resolved.