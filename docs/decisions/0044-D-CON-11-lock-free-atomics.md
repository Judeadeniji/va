# D-CON-11 — Lock-Free Atomics Guarantee

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Nyx needs to guarantee that hardware lock-free atomic operations are available for supported types, without hidden lock table fallbacks that can cause deadlocks in no_std interrupt handlers.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Hardware lock-free atomics with compile-time capability query** (proposed) | All supported integer/pointer atomics up to target pointer width (8–64 bits on v0 64-bit targets in D-CMP-5) are guaranteed hardware lock-free in core. Atomic(T) is a compile-time error on widths lacking native lock-free instructions — never a hidden lock fallback. Expose `@atomic_lock_free(T)` comptime query so libraries can branch explicitly. | Zero runtime cost for lock-free operations; no hidden libatomic deadlocks; libraries can branch at comptime; clear opt-in for targets without lock-free support. | Requires compile-time capability query; some targets may not support lock-free for all widths. |
| **B — Hidden lock fallback** | Compiler emits libatomic calls automatically for unsupported widths. | Automatic fallback for unsupported widths. | Hidden lock tables cause subtle deadlocks in no_std interrupt handlers; unpredictable runtime cost; contradicts "zero hidden control flow". |
| **C — Software-only atomics for all widths** | Always use software atomics (test-and-loop) regardless of hardware support. | Works everywhere; no hardware dependency. | Performance overhead; defeats the purpose of hardware atomics; silent performance variability. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** All supported integer/pointer atomics up to target pointer width (8–64 bits on v0 64-bit targets in D-CMP-5) are guaranteed hardware lock-free in core. Atomic(T) is a compile-time error on widths lacking native lock-free instructions — never a hidden lock fallback. Expose `@atomic_lock_free(T)` comptime target capability query so libraries can branch explicitly at comptime when needed.

## Why

- Hidden lock tables (like libatomic) cause subtle deadlocks in no_std interrupt handlers and shared memory (Q-MEM-4).
- Exposing compile-time lock-free guarantees lets libraries make explicit decisions rather than silently falling back.
- Consistent with Nyx's "zero hidden control flow" principle.

## Consequences

- **Easier:** Predictable atomic performance; libraries can optimize based on target capabilities.
- **Harder:** Code must handle widths that lack lock-free support at comptime; `@atomic_lock_free(T)` explicit check required.

## Open questions

- None. Q-CON-4 is closed by this decision.

## Open sub-questions (resolved)

- **Q-CON-4 — Lock-free atomics guarantee:** Resolved — hardware lock-free for supported widths; compile-time error on unsupported widths; `@atomic_lock_free(T)` explicit query.

**Note:** All open sub-questions are now resolved.