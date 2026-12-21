# D-MOD-6 — Versioning

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Package versioning must give consumers unambiguous compatibility guarantees while
preventing package versions from being coupled to compiler releases. This decision
locks full SemVer 2.0.0 for v0, pre-1.0 compatibility rules, opt-in
pre-releases, build metadata immutability, separate language editions, and
yanked-version policy.

## Options considered

1. **Proposed full SemVer 2.0.0 + pre-1.0 rules + opt-in pre-releases + immutable +build + separate language editions + yanked-version policy.**
   - *Pros:* Industry-standard versioning; unambiguous compatibility signals; clear upgrade paths; separates language/package versions; yanked versions don't silently propagate.
   - *Cons:* More complex version resolution logic than bare semver; requires resolver changes.

2. **Bare SemVer 2.0.0 without pre-1.0 rules or opt-in pre-releases.**
   - *Pros:* Simpler resolver.
   - *Cons:* Pre-1.0 version ambiguity (what does 0.2.0 → 0.3.0 mean?); pre-releases silently selected; no build metadata immutability guarantees; language/package coupling.

3. **Calendar versioning or date-based versions.**
   - *Cons:* No compatibility semantics; consumers cannot reason about upgrades; not industry-standard.

## Decision

**Full Semantic Versioning 2.0.0.** Packages are versioned using full SemVer (X.Y.Z[-prerelease][+build]).

**Pre-1.0 compatibility rules.** For 0.x.y where x > 0, minor bumps (0.2.0 → 0.3.0) are treated as breaking and patch bumps (0.2.1 → 0.2.2) as compatible. For 0.0.z, every patch bump is breaking.

**Opt-in pre-releases.** Standard version constraints (such as ^1.2.0 or ^0.3.0) never resolve to a pre-release version (1.3.0-alpha.1, 2.0.0-rc.1) unless the consumer explicitly opts into a pre-release constraint on that exact X.Y.Z tuple. Pre-release ordering follows strict SemVer 2.0.0 numeric and ASCII precedence rules.

**Build metadata immutability.** Build metadata carries zero precedence weight per SemVer 2.0.0. Each X.Y.Z[-prerelease] tuple identifies a single immutable release—republishing the same version tuple with different +build metadata is rejected, and lockfiles verify integrity via cryptographic content hashes rather than +build tags.

**Separate language editions.** The language versions separately from packages (see 18-specification-and-ecosystem.md). A package declares its minimum language edition in its manifest, is compiled under its own declared edition during from-source target builds (D-CMP-5), and has its edition requirement checked upfront by the resolver before building.

**Yanked versions.** Yanked versions are excluded from fresh dependency resolution and lockfile updates, but remain resolvable when already pinned in an existing lockfile (with a warning).

**Why.** Full SemVer 2.0.0 gives consumers unambiguous compatibility, pre-release isolation, and artifact-immutability guarantees, while separating language editions prevents package versions from being coupled to compiler releases.

## Consequences

- **Easier:** Package consumers have clear upgrade signals; version resolution is deterministic; pre-releases require explicit opt-in; yanked versions don't silently propagate.
- **Harder:** Version resolution logic is more complex than bare semver; resolver must handle pre-1.0 compatibility rules, build metadata verification, and language edition checks.
- **Foreclosed:** No bare-semver-only versioning; no implicit pre-release selection; no calendar/date-based versions.
- **Updates needed:** `08-modules-and-packages.md` D-MOD-6 section updated (completed); `0008-D-MOD-6-versioning.md` created; `README.md` D-MOD-6 row added.

## Open questions

- Q-MOD-2: Can two packages export the same module name, and how is the collision reported? (open)
- Q-MOD-3: Are dependencies allowed to be conditional on the target platform? (open)
- Q-MOD-4: Is there a build script hook (`build.nyx`), or is the build config standalone? (open)