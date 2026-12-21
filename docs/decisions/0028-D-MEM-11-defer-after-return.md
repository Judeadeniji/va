# D-MEM-11 — defer Runs After Return Expression Evaluation

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

When a function returns a value derived from a resource that is cleaned up by `defer`, the ordering of `defer` execution relative to return-value evaluation determines whether use-after-free is possible.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — defer after return evaluation** (proposed) | The return expression is evaluated into the return slot first; then `defer` runs; then control returns to the caller. | Prevents use-after-free when returning a value derived from a deferred-cleanup resource. | Slightly less intuitive than "defer runs before return". |
| **B — defer before return evaluation** | `defer` runs first, then the return expression is evaluated. | Matches intuition that cleanup happens before exit. | Enables use-after-free: `defer alloc.free(buf); return parse(buf)` would free `buf` before `parse` reads it. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `defer` executes after the return expression is evaluated into the return slot, and before control returns to the caller. Evaluating the return first prevents use-after-free bugs when returning a value derived from a resource cleaned up in `defer` (e.g., `defer alloc.free(buf); return parse(buf)`).

## Why

- Prevents a class of use-after-free bugs in safe code.
- Aligns with Q-ERR-1 (banning `?` inside `defer`) to keep `defer` semantics simple and predictable.

## Consequences

- **Easier:** Safe pattern `defer free(buf); return parse(buf)` works correctly.
- **Harder:** Callers cannot rely on `defer` running before the return value is fully computed.

## Open questions

- None. Q-MEM-3 is closed by this decision.

## Open sub-questions (resolved)

- **Q-MEM-3 — defer vs. return evaluation:** Resolved — return expression evaluates first, then `defer` runs, then control returns.

**Note:** All open sub-questions are now resolved.