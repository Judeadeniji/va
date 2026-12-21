# D-CMP-7 — Incremental builds

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Nyx needs an incremental build system that tracks when modules need recompilation. The design must balance simplicity (for v0) with correctness, avoiding the complexity of query-based systems like Salsa that would be the right long-term answer but the wrong v0 answer. Content hashing at the module level provides most of the benefit with minimal complexity.

## Options considered

1. **Per-module content hashing (proposed).** A module is recompiled when its source or any of its dependencies' public interfaces change. The cache lives in `.nyx-cache/` and is keyed by compiler version, target, and flags. A full rebuild is always available with `--force`.
   - *Pros:* Simple to implement; sufficient for most workflows; deterministic rebuilds; no cross-machine cache issues since hashes are content-based only.
   - *Cons:* Not incremental within a module's own compilation (but this is acceptable for v0).

2. **Salsa-style query-based incremental compilation.** Full dependency tracking at the expression/function level; precise incremental rebuilds; cross-machine cache sharing via a central content-addressable store.
   - *Cons:* Significant implementation complexity; not appropriate for v0; would delay shipping the compiler; adds moving parts (remote cache server, content-addressable storage) that the language cannot yet afford.

3. **No incremental builds.** Always force a full rebuild.
   - *Cons:* Unacceptable ergonomics; every change triggers a full recompilation; poor developer experience.

## Decision

**Per-module content hashing.** A module is recompiled when its source or any of its dependencies' public interfaces change. The cache lives in `.nyx-cache/` and is keyed by compiler version, target, and flags. A full rebuild is always available with `--force`.

**Why.** Module-level granularity is simple and gets most of the benefit. Query-based incremental compilation (Salsa-style) is the right long-term answer and the wrong v0 answer.

## Consequences

- **Easier:** Incremental builds are "good enough" for v0; simple content-hash based cache; deterministic rebuilds; `--force` always available.
- **Harder:** Cache misses trigger full recompilation; cross-machine cache sharing is not supported (hashes are content-only, no timestamps or machine-specific paths).
- **Foreclosed:** Salsa-style query-based incremental compilation is deferred to post-v0; no cross-machine cache sharing in v0.
- **Updates needed:** `12-compilation.md` D-CMP-7 section updated (completed); `0006-D-CMP-7-incremental-builds.md` created.

## Open questions

- Q-CMP-7: Implementation language and bootstrap — OCaml stays for 1.0, self-hosted later (proposal: yes) — open.
- Q-CMP-8: Separate `nyx check` mode? (proposal: open) — open.