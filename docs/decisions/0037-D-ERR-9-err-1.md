# D-ERR-9 — Disallow `?` Inside `defer` Blocks

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Error propagation in Nyx uses postfix `?` and `return` for explicit error handling. `defer` blocks execute on every exit path, including when an earlier error is already being returned. Allowing `?` inside `defer` blocks would create ambiguity in error handling semantics.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Disallow `?` and `return` in `defer` blocks** (proposed) | Compile-time error if `?` or `return` appears inside `defer` blocks. Errors must be handled explicitly inline via `_ = expr`, `unreachable`, or `if @is_error(x)` / `switch` constructs. | Prevents error handling ambiguity on exit paths; ensures all `defer` cleanups run with the current error context; aligns with "errors as values" and "explicit" design principles. | Slightly more verbose error handling in cleanup code. |
| **B — Allow `?` in `defer` blocks** | Allow `?` and `return` inside `defer` blocks. | More flexible error propagation in cleanup code. | Creates ambiguity: which error takes precedence when multiple `defer` blocks execute on exit? Risk of skipping cleanup in error paths. |
| **C — Allow `?` with special semantics** | Allow `?` in `defer` but require explicit error tagging or context. | Attempts to balance flexibility with clarity. | Adds complexity to language semantics; complicates error propagation rules. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Disallow `?` and `return` inside `defer` blocks with a compile-time error. Errors during cleanup must be handled explicitly inline via `_ = expr`, `unreachable`, or `if @is_error(x)` / `switch` constructs. This ensures all `defer` cleanups run with the current error context and prevents ambiguity in error handling on exit paths.

## Why

- `defer` executes on every exit path, including when an error is already being returned.
- Allowing `?` inside `defer` would create ambiguity: which error takes precedence?
- Violates "errors as values" principle by allowing implicit error overwriting.
- Aligns with Q-ERR-1's design principle of explicit error handling.

## Consequences

- **Easier:** Clear, predictable error propagation; all `defer` cleanups run with consistent error context.
- **Harder:** Slightly more verbose cleanup code requiring explicit error handling.

## Open questions

- None. Q-ERR-1 is closed by this decision.

## Open sub-questions (resolved)

- **Q-ERR-1 — `?` inside defer:** Resolved — `?` and `return` are disallowed inside `defer` blocks with compile-time errors.

**Note:** All open sub-questions are now resolved.