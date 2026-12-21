# D-MEM-10 — Allocator Failure Returns Error Union

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Allocators can fail (out of memory, invalid alignment). Nyx needs a consistent mechanism for allocator failure that integrates with the existing error handling model (errors as values, postfix `?` propagation).

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Error union `T \| AllocError`** (proposed) | Allocators return `T \| AllocError` (e.g., `OutOfMemory`, `InvalidAlignment`). Failure integrates with postfix `?` propagation. | Consistent with "errors as values"; preserves failure cause; callers can recover or wrap explicitly. | Requires callers to handle failure at every allocation site. |
| **B — `?T` optional return** | Allocators return `?T` on failure. | Minimal syntax at call site. | Loses failure cause (why did allocation fail?); `?T` is reserved for normal absence, not allocator errors. |
| **C — Implicit abort / panic** | Allocation failure aborts the process. | Simplest for callers who never want to handle OOM. | No way to recover; hides failure cause; contradicts "errors as values" and "explicit allocators". |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Allocators can fail and return an error union (`T | AllocError`, e.g., `OutOfMemory` vs `InvalidAlignment`), never `?T` or an implicit abort. Failure integrates directly with postfix `?` propagation and preserves the failure cause. Callers wanting to abort on OOM can wrap explicitly.

## Why

- Consistent with "errors as values" and "postfix `?` for propagation."
- Preserves diagnostic information about *why* allocation failed.
- Reserves `?T` for normal absence, not resource exhaustion.

## Consequences

- **Easier:** Predictable, inspectable error handling; callers can choose to recover or abort explicitly.
- **Harder:** Every allocation site potentially carries error handling; callers must be disciplined.

## Open questions

- None. Q-MEM-2 is closed by this decision.

## Open sub-questions (resolved)

- **Q-MEM-2 — Allocator failure type:** Resolved — error union `T | AllocError`, never `?T` or implicit abort.

**Note:** All open sub-questions are now resolved.