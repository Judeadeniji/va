# D-DIA-7 — Limits and behavior

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Cascade errors bury the real one. A limit is a feature, but the limit must be overrideable for tooling, and color/exit-code behavior must be predictable enough that editors and CI pipelines can rely on it.

## Options considered

1. **Proposed: At most 20 errors by default (`--error-limit` default), color auto-detected from TTY, `--color=always` override.**
   - *Pros:* Stops cascade noise early; sensible terminal behavior by default.
   - *Cons:* Limited for tooling; color detection incomplete.
2. **Alternative: No error limit by default.**
   - *Cons:* Cascade errors can bury root causes; tooling cannot collect full diagnostics in one pass.
3. **Alternative: Different default limit (e.g., 10 or 50).**
   - *Cons:* Arbitrary choice without evidence.

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** At most 20 errors by default before the compiler stops (`--error-limit`), because the 21st error is usually a cascade.

**`--error-limit=0` means unlimited.** Editors, LSP servers, `--message-format=json` agents (D-DIA-4), and `nyx fix` (D-DIA-3) can collect full diagnostics in one pass without truncation. Warnings and lints (W/L) do not count toward `--error-limit` unless promoted to errors via `-Werror` or `--deny`. When truncated, the compiler emits a clear closing line (e.g. `aborting due to 20 errors; pass --error-limit=0 to show all`).

**Color mode.** `--color=auto|always|never` — all three modes are supported. Precedence is locked: explicit CLI `--color` flag > non-empty `NO_COLOR` environment variable > `CLICOLOR_FORCE` > TTY detection. `--message-format=json` never embeds ANSI escape codes inside JSON payloads even if `--color=always` is passed.

**Exit codes.** CLI exit behavior is deterministic so scripts and CI do not rely on ad-hoc codes: `0` when zero errors occur (even if warnings/lints were emitted); `1` when any error (or promoted warning/lint) is emitted; `2` for invalid CLI usage or an internal compiler error (ICE).

## Why

Cascade errors bury the real one. A limit is a feature, but the limit must be overrideable for tooling, and color/exit-code behavior must be predictable enough that editors and CI pipelines can rely on it.