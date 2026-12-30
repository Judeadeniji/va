# D-CMP-6 — Build modes

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

The compiler needs to expose multiple build modes to users, each with different trade-offs between optimization level, safety checks, and debug info. Users expect familiar modes like `debug`, `release-safe`, `release-fast`, and `release-small` to control compiler behavior without changing program semantics. This decision formalizes the four-mode split that was already accepted in the design.

The build modes are selected by distinct flags (`--release-safe`, `--release-fast`, `--release-small`) rather than a single overloaded `--release` flag, avoiding the wrong trade-off of forcing users to choose between correctness and performance.

## Options considered

1. **Proposed four-mode split** — Keep the four modes as proposed: debug (default), release-safe, release-fast, release-small. Each mode has a distinct flag and its own combination of safety checks and debug info.
2. **Single `--release` flag** — One flag that forces users into a single trade-off. Rejected: this forces users to choose between correctness checks and performance, which is the wrong trade to force for a systems language.
3. **Additional modes** — Add modes like `release-min` or `release-max`. Rejected: unnecessary complexity without clear benefit.

## Decision

Three modes selected by distinct flags:

| Mode | Flags | Safety checks | Debug info |
| --- | --- | --- | --- |
| debug | (default) | all on | yes |
| release-safe | `--release-safe` | all on | optional |
| release-fast | `--release-fast` | all on; `debug_assert` stripped | no |
| release-small | `--release-small` | all on | no |

**Amended 2026-12-30 (decision 0091).** The release-fast row originally read
"bounds off, overflow wraps". Bounds checks were already retained under
D-SAF-10, and plain arithmetic now panics on overflow in every mode, so the
row above states the current rule. The four-mode split itself is unchanged.

**Why.** The three-way split between "safe", "fast", and "small" is the minimum that covers real use. A single `--release` flag forces users to choose between correctness checks and performance, which is the wrong trade to force.

## Consequences

- **Easier:** Users can express performance/correctness trade-offs explicitly via flags; tooling can target specific modes.
- **Harder:** The compiler must maintain multiple pass pipelines and flag-handling logic, which increases compilation complexity.
- **Foreclosed:** No single `--release` flag; any future mode addition requires a new decision.
- **Updates needed:** `12-compilation.md` D-CMP-6 section updated (completed); `README.md` settled table rows added (completed); `0004-D-CMP-6-build-modes.md` created.

## Open questions

- Q-CMP-6: Is there a separate `va check` mode that only typechecks, for editors and CI? (open)
- Q-CMP-7: Incremental builds — per-module hashing vs. Salsa-style query-based (proposal: per-module hashing) — open.
- Q-CMP-8: Implementation language and bootstrap — OCaml stays for 1.0, self-hosted later (proposal: yes) — open.