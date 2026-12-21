# D-FUN-7 — No Inline Keyword; #[inline] Attribute as Hint

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

The language must decide whether to provide an `inline` keyword in surface syntax, and whether it has any binding-side effect beyond a hint to the optimizer.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — No `inline` keyword; `#[inline(always)]` / `#[inline(never)]` attributes** (proposed) | Attributes only, treated as backend optimization hints with zero linkage side effects. | Avoids C/C++ conflation of inlining with linkage rules; gives explicit control over LLVM cost model (D-CMP-3); no hidden ABI implications. | Slightly more verbose than a keyword; optimizer may ignore hints. |
| **B — `inline` keyword with linkage effects** | Keyword that both hints inlining and may affect symbol visibility/linkage. | Familiar from C/C++; concise syntax. | Conflates optimization with linkage; creates ABI implications; hidden complexity in symbol resolution. |
| **C — No inline mechanism** | No way to hint inlining at all. | Simplest language surface; optimizer decides freely. | No way for performance-critical code to express inlining intent; LLVM cost model ignored. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** No `inline` keyword in surface syntax; provide `#[inline(always)]` / `#[inline(never)]` attributes purely as backend optimization hints with zero linkage side effects.

## Why

- Avoids C/C++'s conflation of inlining with linkage rules
- Gives low-level code explicit control over LLVM's cost model (D-CMP-3)
- Attributes are pure hints; the optimizer is free to ignore them

## Consequences

- **Easier:** No hidden linkage implications; clean separation of optimization hint from ABI
- **Harder:** Slightly more verbose than a keyword; hints may be ignored by optimizer

## Open questions

- None. Q-FUN-2 is closed by this decision.

**Note:** All open sub-questions are now resolved.