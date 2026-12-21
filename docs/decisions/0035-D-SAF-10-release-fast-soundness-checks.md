# D-SAF-10 — release-fast Retains Soundness-Critical Checks

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

`release-fast` is Nyx's most aggressive optimization mode. The question is whether soundness-critical checks (bounds, tag/null, `@int_cast(x)`) can be stripped globally.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Retain soundness checks** (proposed) | `release-fast` strips `debug_assert` and debug instrumentation but retains bounds checks, tag/null checks, and `@int_cast(x)` unless statically proven redundant. | Safe code remains sound in release-fast; no C-style UB from globally stripped checks. | Slightly less aggressive optimization than full stripping. |
| **B — Strip all checks globally** | All runtime checks removed in release-fast. | Maximum performance. | Turns safe code into C-style UB; breaks Q-SAF-1. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `release-fast` strips `debug_assert` and debug instrumentation, but retains all soundness-critical checks (bounds, tag/null, `@int_cast(x)`) unless statically proven redundant. Stripping bounds checks globally would turn safe code into C-style UB and break Q-SAF-1. Unchecked indexing/casts must be explicit per-call-site `unsafe` operations, never toggled globally by a compiler flag.

## Why

- Preserves Q-SAF-1 (hard soundness guarantee) in all optimization modes.
- Unchecked operations remain explicit opt-ins at the call site, never global flags.

## Consequences

- **Easier:** Safe code is sound even in release-fast.
- **Harder:** release-fast is not as fast as a fully-unsafe C equivalent.

## Open questions

- None. Q-SAF-4 is closed by this decision.

## Open sub-questions (resolved)

- **Q-SAF-4 — release-fast check policy:** Resolved — release-fast retains soundness-critical checks; unchecked ops require explicit unsafe.

**Note:** All open sub-questions are now resolved.