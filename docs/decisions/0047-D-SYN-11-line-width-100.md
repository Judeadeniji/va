# D-SYN-11 — Canonical Line Width: 100 Characters

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

The formatter must choose a canonical line width. The two main candidates are 80 (traditional terminal width) and 100 (modern wider diffs and error unions).

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — 100 characters** (proposed) | Canonical `nyx fmt` target width is 100 columns. | Explicit types, error unions (`T \| Error`), and package-qualified imports wrap less awkwardly; fits cleanly in side-by-side diffs; modern monitor-friendly. | Wider lines may not fit on narrow terminals or small diff windows. |
| **B — 80 characters** | Canonical `nyx fmt` target width is 80 columns. | Traditional terminal width; works on narrow screens; classic convention. | Explicit types, error unions, and qualified imports wrap awkwardly; more vertical space consumed. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** 100 characters as the canonical `nyx fmt` target width.

## Why

- Explicit types and error unions (`T | Error`) wrap less awkwardly at 100 columns
- Package-qualified imports benefit from wider lines
- Fits cleanly in side-by-side diffs on modern displays

## Consequences

- **Easier:** Less wrapping for common Nyx constructs; cleaner diffs
- **Harder:** May not fit narrow terminals or small diff windows

## Open questions

- None. Q-SYN-6 is closed by this decision.

**Note:** All open sub-questions are now resolved.