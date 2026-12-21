# D-VAL-9 — No Function-Local Mutable Static Storage

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

The language must decide whether functions can declare local mutable `static`-style persistent storage that survives across calls.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — No local mutable static** (proposed) | Disallow function-local mutable static variables; allow only compile-time `const` declarations inside functions; persistent mutable state is explicit at module scope. | No hidden global state; no data-race hazards across `std.thread`; predictable initialization order; no hidden side effects. | Some patterns require module-level state instead; slightly more explicit boilerplate. |
| **B — Allow local mutable static** | Allow `static` declarations inside functions with persistent mutable state across calls. | Convenient for caches, singletons, and counters without module pollution. | Hides global state; introduces data-race hazards across `std.thread`; complicates initialization order; violates explicit-state principle. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** No function-local mutable static variables; allow only compile-time `const` declarations inside functions. Any persistent mutable state is explicit at module scope.

## Why

- Function-local mutable statics hide global state and introduce data-race hazards across `std.thread`
- Initialization order complications are avoided by keeping persistent state at module scope
- Consistent with Nyx's "explicit, predictable" design principles

## Consequences

- **Easier:** No hidden global state; predictable initialization; no data-race hazards
- **Harder:** Persistent state must be module-scoped; some patterns require more explicit boilerplate

## Open questions

- None. Q-VAL-4 is closed by this decision.

**Note:** All open sub-questions are now resolved.