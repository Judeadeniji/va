# D-MEM-14 — Explicit Lexical Regions via defer

**Status:** Accepted (2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Region-based memory management could simplify arena-style allocation, but Nyx's strict non-RAII rule forbids hidden destructor calls on scope exit. Regions must therefore be explicit values managed through `defer`.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Explicit regions + defer + escape checks** (proposed) | Regions are explicit values: `var r = Region.init(backing); defer r.deinit()`. Compile-time escape checks prevent region-allocated slices/pointers from escaping the region's lexical scope. | Preserves Nyx's non-RAII rule (zero hidden destructor calls); static escape checks prevent leaks. | Regions are manual; escape checks add compile-time complexity. |
| **B — Implicit lexical regions** | Compiler-managed regions freed at scope exit. | Zero annotation overhead. | Violates Nyx's non-RAII rule — hidden destructor calls on scope exit. |

## Decision

**Accepted (2026-12-20).** Regions are explicit values cleaned up via `defer` (e.g., `var r = Region.init(backing); defer r.deinit()`), paired with compile-time escape checks. Keeping deallocation explicit via `defer` preserves Nyx's strict non-RAII rule (zero hidden destructor calls on scope exit), while static escape checks prevent region-allocated slices/pointers from escaping the region's lexical scope.

## Why

- Preserves Nyx's core principle of no hidden control flow / no RAII.
- Escape checks provide static safety without runtime cost.

## Consequences

- **Easier:** No hidden destructor calls; explicit and predictable deallocation.
- **Harder:** Users manage region lifetimes manually; escape checks add compile-time complexity.

## Open questions

- None. Q-MEM-6 is closed by this decision.

## Open sub-questions (resolved)

- **Q-MEM-6 — Lexical regions:** Resolved — explicit region values cleaned up via defer, with compile-time escape checks.

**Note:** All open sub-questions are now resolved.