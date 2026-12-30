# D-ERR-12 — Error Tags Are Opaque and ABI-Unstable

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Error tags in VA are internal integers used for error identification. External FFI and wire protocols must not depend on compiler-assigned tag numbers directly.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Opaque internal tags, explicit integer-backed error enums for FFI** (proposed) | Internal error tag integers are opaque and outside the versioned VA internal calling convention (decision [0094](0094-versioned-internal-abi.md)). FFI and wire protocols must use explicit integer-backed error enums (`error(i32) { ... }` / `#[repr(i32)]`) with explicit boundary conversion. | Preserves zero-cost integer tagging internally; keeps external ABIs rock-solid; wire values unaffected by adding unrelated errors anywhere in the codebase. | Requires explicit boundary conversion layer between internal tags and external representations. |
| **B — Expose internal tag numbers to FFI** | Internal error tag integers are directly usable in FFI and wire protocols. | No boundary conversion layer needed. | Adding an unrelated error anywhere in the codebase silently renumbers wire values; breaks backward compatibility. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Internal error tag integers are opaque and outside the versioned VA internal calling convention (decision [0094](0094-versioned-internal-abi.md)). FFI and wire protocols must use explicit integer-backed error enums (`error(i32) { ... }` / `#[repr(i32)]`) with explicit boundary conversion. Exposing compiler-assigned tag numbers directly to FFI or serialization means adding an unrelated error anywhere in the codebase silently renumbers wire values. Explicit integer-backed error sets preserve zero-cost integer tagging internally while keeping external ABIs rock-solid.

## Why

- Prevents silent renumbering of wire values when new errors are added.
- Preserves internal zero-cost integer tagging while requiring explicit external ABI definitions.
- Error tag values are outside the versioned VA internal calling
  convention (decision [0094](0094-versioned-internal-abi.md)): the
  ABI version governs how values travel across VA-to-VA calls, not
  the numeric identity a tag happens to carry inside a build.

## Consequences

- **Easier:** External ABIs are rock-solid; wire values unaffected by internal code changes.
- **Harder:** Requires explicit boundary conversion layer between internal tags and external representations.

## Open questions

- None. Q-ERR-5 is closed by this decision.

## Open sub-questions (resolved)

- **Q-ERR-5 — Numeric values of error tags:** Resolved — internal tags are opaque; FFI uses explicit integer-backed error enums.

**Note:** All open sub-questions are now resolved.