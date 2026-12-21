# D-MOD-10 — Duplicate Module Names Across Packages

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Nyx must decide how to handle the case where two different packages export modules with the same name (e.g., both expose `net.Socket`).

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Isolated root namespaces per package** (proposed) | Each package has an isolated root namespace. Imports always qualify through the consumer's local dependency alias in `nyx.toml` (`dep_a.net.Socket` vs. `dep_b.net.Socket`). Duplicate dependency aliases in the same manifest fail with a compile-time manifest error (E00xx). | Eliminates C-style global symbol collisions across transitive dependencies without forcing global package-name prefixes on internal module paths. | Some tooling may need to track dependency aliases more carefully; alias collisions in `nyx.toml` need clear error messages. |
| **B — Global package-name prefixes** | Internal module paths are prefixed with the package name to avoid collisions. | No alias tracking needed at the manifest level. | Forces global package-name prefixes on internal module paths; verbose; goes against Nyx's principle of explicit, local dependency declaration. |
| **C — Error on any duplicate** | Any duplicate module name across packages is a hard error. | Simple rule; always explicit about conflicts. | Too restrictive; many legitimate cases of independently-developed modules exposing the same utility types. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Allowed — each package has an isolated root namespace. Imports always qualify through the consumer's local dependency alias in `nyx.toml` (`dep_a.net.Socket` vs. `dep_b.net.Socket`). Duplicate dependency aliases in the same manifest fail with a compile-time manifest error (E00xx).

## Why

- Eliminates C-style global symbol collisions across transitive dependencies without forcing global package-name prefixes on internal module paths
- Consistent with Nyx's explicit-local-dependency-declaration principle
- Alias-based resolution in `nyx.toml` makes intent clear at the call site

## Consequences

- **Easier:** No global symbol collisions; clear alias-based dependency declaration
- **Harder:** Tooling must track dependency aliases; alias collisions in `nyx.toml` produce explicit errors

## Open questions

- None. Q-MOD-2 is closed by this decision.

**Note:** All open sub-questions are now resolved.