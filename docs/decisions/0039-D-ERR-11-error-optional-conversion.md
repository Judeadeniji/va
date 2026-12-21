# D-ERR-11 — Explicit Error/Optional Conversion Only

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Nyx needs explicit conversion forms between error unions (`T | E`) and optional types (`?T`). Implicit coercion would silently discard failure causes or invent errors for null values, making control flow opaque.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Explicit conversions only** (proposed) | Forbid implicit coercion; provide explicit conversion forms via `switch`: `T \| E` → `?T` via `switch expr { case ok => ok else => null }`; `?T` → `T \| E` via `switch opt { case val => val else => return MyError }`. | Makes error loss and error synthesis grep-able at call sites; prevents silent data loss; explicit about intent. | More verbose than implicit coercion. |
| **B — Implicit coercion** | Implicitly convert `T \| E` to `?T` and vice versa. | Less verbose call sites. | Silently discards failure causes; invents errors for null; control flow hidden at call sites. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Forbid implicit coercion between error unions and optional types. Provide explicit conversion forms only:

* `T | E` → `?T`: `switch expr { case ok => ok else => null }` (explicitly drops the error).
* `?T` → `T | E`: `switch opt { case val => val else => return MyError }` (explicitly invents an error).

Implicitly converting `T | E` to `?T` silently discards failure causes, while implicitly inventing an error for null hides control flow. Explicit forms keep error loss and error synthesis grep-able at the call site.

## Why

- Error loss should never be silent; explicit forms make it grep-able.
- Error synthesis should never be hidden; callers must explicitly choose error tags.
- Consistent with Nyx's "explicit" design principles.

## Consequences

- **Easier:** Error handling intent is explicit and grep-able; no silent data loss.
- **Harder:** More verbose call sites for conversions between error unions and optionals.

## Open questions

- None. Q-ERR-4 is closed by this decision.

## Open sub-questions (resolved)

- **Q-ERR-4 — Converting `T | E` and `?T`:** Resolved — explicit conversion forms only; no implicit coercion.

**Note:** All open sub-questions are now resolved.