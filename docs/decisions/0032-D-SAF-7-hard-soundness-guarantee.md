# D-SAF-7 — Hard Soundness Guarantee for Safe Code

**Status:** Accepted (2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Nyx must define what "safe code" guarantees. Undefined behavior in safe code would violate the language's safety contract.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Hard soundness guarantee** (proposed) | Zero UB in safe code; UB is strictly confined to explicit `unsafe` / FFI boundaries. Any safe-code UB bug is a mandatory soundness fix. | Safe Nyx code can never exhibit UB; predictable security model; matches D-ECO-1 UB appendix. | Compiler and std must be rigorous; any safe-code UB is a release-blocking bug. |
| **B — Practical/best-effort safety** | Safe code is "mostly safe" with rare UB edge cases tolerated. | Lower implementation burden. | Unpredictable; security-sensitive code cannot rely on safe-code guarantees. |

## Decision

**Accepted (2026-12-20).** Hard soundness guarantee: zero UB in safe code. Undefined behavior is strictly confined to explicit `unsafe` / FFI boundaries (per the D-ECO-1 UB appendix). Safe Nyx code can never exhibit UB; any compiler or std bug allowing UB without `unsafe` is treated as a mandatory soundness fix (per D-ECO-5). Safe code guarantees memory/type soundness while permitting deterministic runtime traps.

## Why

- Provides a predictable security model for safe code.
- Aligns with D-ECO-1's UB appendix (UB confined to unsafe/FFI boundaries).
- Matches D-ECO-5's soundness-bugfix exception to compatibility guarantees.

## Consequences

- **Easier:** Users can trust safe code; security analysis is simpler.
- **Harder:** Compiler and std development must be rigorous about soundness; any safe-code UB is release-blocking.

## Open questions

- None. Q-SAF-1 is closed by this decision.

## Open sub-questions (resolved)

- **Q-SAF-1 — Safe-code guarantee:** Resolved — hard soundness guarantee; UB confined to `unsafe`/FFI boundaries.

**Note:** All open sub-questions are now resolved.