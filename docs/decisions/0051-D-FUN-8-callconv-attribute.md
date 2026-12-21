# D-FUN-8 — extern "C" Plus Parameterized #[callconv]

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

The language must decide how to express calling conventions for FFI and platform-specific calling conventions.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — extern "C" + #[callconv("...")]** (proposed) | `extern "C"` for platform C ABI (D-ECO-6); parameterized `#[callconv("sysv64")]`, `#[callconv("win64")]`, `#[callconv("stdcall")]`, `#[callconv("naked")]`, validated against the active target triple (D-CMP-5). | Covers standard FFI cleanly across OS targets; one parameterized attribute handles architecture/OS-specific conventions without keyword sprawl; target-triple validation catches mismatches at compile time. | Slightly more verbose than bare keywords; requires target-triple awareness in validation. |
| **B — Dedicated keywords per convention** | Keywords like `cdecl`, `stdcall`, `sysv64`, `win64` in surface syntax. | Familiar from C/C++; concise per-convention syntax. | Keyword/attribute sprawl; OS- and arch-specific keywords pollute the language surface; no target-triple validation. |
| **C — Only extern "C"** | No support for non-C calling conventions; platform-specific code uses assembly or external packages. | Simplest language surface; C ABI covers most FFI needs. | Cannot call platform-specific APIs (interrupt handlers, syscalls, OS callbacks) directly; requires assembly blocks for non-C conventions. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Use `extern "C"` (D-ECO-6) for the platform C ABI, plus parameterized `#[callconv("...")]` ("sysv64", "win64", "stdcall", "naked") validated against the active target triple (D-CMP-5).

## Why

- `extern "C"` covers standard FFI cleanly across OS targets
- One parameterized attribute handles architecture- or OS-specific conventions without keyword/attribute sprawl
- Target-triple validation catches convention mismatches at compile time rather than producing broken binaries

## Consequences

- **Easier:** Clean FFI story; no keyword sprawl; compile-time validation of conventions
- **Harder:** Slightly more verbose than bare keywords; requires target-triple awareness

## Open questions

- None. Q-FUN-3 is closed by this decision.

**Note:** All open sub-questions are now resolved.