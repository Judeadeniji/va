# D-SYN-10 — Require Explicit Main Entry Point

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

The language must decide whether executable programs require an explicit `main` entry point or allow top-level executable statements at module scope.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Require explicit main** (proposed) | Executable builds require an explicit `fn main()` entry point; no top-level executable statements. | Keeps module initialization purely declarative; predictable import order; clean library reuse; easier `nyx test` isolation. | Slightly more boilerplate for scripts; users must write `fn main()`. |
| **B — Allow top-level executable statements** | Permit imperative statements at module scope that run on import. | Less boilerplate for quick scripts; familiar from Python/Ruby. | Creates hidden import-order side effects; conflates module init with execution; unpredictable in `nyx test`. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Require an explicit `main` entry point for executable builds; disallow top-level executable statements. Purely declarative module scope keeps library reuse and `nyx test` predictable.

## Why

- Top-level imperative statements create hidden import-order side effects and unpredictable test behavior
- Purely declarative module scope aligns with Nyx's principle of explicit, predictable control flow
- Consistent with "no hidden control flow" design principle

## Consequences

- **Easier:** Predictable module initialization; clean library reuse; easier `nyx test` isolation
- **Harder:** More boilerplate for quick scripts; explicit `fn main()` required

## Open questions

- None. Q-SYN-5 is closed by this decision.

**Note:** All open sub-questions are now resolved.