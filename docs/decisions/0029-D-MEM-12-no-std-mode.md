# D-MEM-12 — no_std / No-Allocator Mode

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Nyx avoids hidden global allocators. Embedded and freestanding targets need a compilation mode with zero OS/allocator dependency.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Explicit allocator passing + no_std mode** (proposed) | Split freestanding core from `std`; freestanding compiles against primitives, slices, atomics, fixed-capacity containers with zero heap dependency. | Matches Nyx's explicit allocator design; supports bare-metal triples (D-CMP-5). | Users must pass allocators explicitly; std-dependent code doesn't compile in no_std. |
| **B — Hidden global allocator** | Provide a default global allocator even in no_std. | Easier for users migrating from other languages. | Contradicts Nyx's "explicit allocators" and "no hidden control flow" principles. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Yes — split freestanding core from `std`, enabled by explicit allocator passing. Freestanding/embedded targets (--no-std or bare-metal triples in D-CMP-5) compile against core (primitives, slices, atomics, fixed-capacity containers) with zero heap dependency.

## Why

- Directly follows from Nyx's explicit allocator design (D-CMP-5).
- No hidden global allocators means freestanding targets are naturally supported.

## Consequences

- **Easier:** Embedded targets compile cleanly with zero heap dependency.
- **Harder:** Users must pass allocators explicitly; `std`-dependent code doesn't compile in no_std.

## Open questions

- None. Q-MEM-4 is closed by this decision.

## Open sub-questions (resolved)

- **Q-MEM-4 — no_std / no-allocator mode:** Resolved — explicit allocator passing; freestanding core separate from std.

**Note:** All open sub-questions are now resolved.