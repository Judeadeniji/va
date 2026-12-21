# D-DIA-3 — Suggestions and fixes

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Diagnostics are only as useful as what you can do about them. A textual suggestion ("advice") is not a fix; only a machine-applicable patch is. `nyx fix` must guarantee that applying it never silently introduces a runtime trap or corrupted code — especially in a language designed for few footguns.

## Options considered

1. **Machine-applicable only, no gating.** `nyx fix` applies every replacement span it emits.
   - *Cons:* Semantics-changing suggestions (e.g. inserting `@int_cast(x)`, which can panic) can silently add runtime traps; placeholder-bearing suggestions produce uncompilable code.
2. **Accepted: machine-applicable + maybe-incorrect + has-placeholders tags + `nyx fix --dry-run` + `--allow-maybe-incorrect` opt-in.**
   - *Pros:* Clear boundary between safe auto-applies and advisory suggestions; `has-placeholders` never applied even with opt-in; dry-run lets users inspect first.
   - *Cons:* More tool surface than auto-applying everything.
3. **Never auto-apply; only `nyx fix --dry-run`.**
   - *Cons:* Too conservative; loses the productivity win of guaranteed fixes.

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Suggestions carry machine-applicable replacement spans, marked in the human output. `nyx fix` applies all machine-applicable suggestions; `nyx fix --dry-run` shows the diff. Suggestions that would change semantics (e.g. adding an `@int_cast(x)` that can panic) are marked "maybe incorrect" and are not applied by default.

**Applicability gating.** Only semantics-preserving, guaranteed-valid patches auto-apply under `nyx fix`. Suggestions that alter runtime behavior or can panic are tagged `"maybe-incorrect"` and are skipped by default. Suggestions carrying `"has-placeholders"` (template tokens that do not compile as-is) are never applied by `nyx fix`, even with an opt-in flag.

**Atomic multi-span edits.** A single suggestion is an atomic list of non-overlapping replacement spans — either all spans in a suggestion apply together or none do. When two separate diagnostics emit overlapping spans, `nyx fix` skips the conflicting edits and reports them rather than splicing corrupted code.

**Convergence, boundaries, and dirty-tree safety.** `nyx fix` runs in a bounded fixpoint loop (up to 4–5 passes) until no new machine-applicable fixes apply, because fixing one diagnostic can unlock others. Edits are restricted to workspace-owned source files; dependencies and `std` are never modified. `nyx fix` refuses to modify files with uncommitted VCS changes unless `--allow-dirty` is passed.

**Opting into maybe-incorrect fixes.** Pass `--allow-maybe-incorrect` to apply semantics-changing suggestions such as `@int_cast(x)` and inspect the diff; `"has-placeholders"` suggestions remain excluded even with this flag.

**Why.** `nyx fix` must never silently inject a runtime trap like `@int_cast(x)` without explicit developer opt-in; separating semantics-preserving patches from advisory suggestions is the exact right boundary for a low-footgun compiler.

## Consequences

- **Easier:** Users can trust `nyx fix` on clean trees; conflicting edits are detected and reported rather than silently corrupting source; bounded passes prevent runaway fix loops.
- **Harder:** Tool must track edit conflict sets, run fixpoint passes, and check VCS dirty state before writing.
- **Foreclosed:** No auto-applying of maybe-incorrect or placeholder-bearing suggestions; no edits to dependencies or std via `nyx fix`; no unconditional `--force` semantics.
- **Updates needed:** `15-diagnostics.md` D-DIA-3 section updated (completed); `0011-D-DIA-3-suggestions-and-fixes.md` created; `README.md` row added.

## Open questions

- Q-DIA-1: Does the compiler suggest fixes for type errors only, or also for borrow-like problems (use-after-free patterns it can see)? (open)
- Q-DIA-2: Is there an "explain this error" URL in the output, or only the code? (open)
- Q-DIA-3: How are warnings from dependencies handled — shown, hidden, or capped? (open)
- Q-DIA-4: Is there a way to snapshot-test diagnostics (golden files with spans) in the compiler's own test suite? (Proposal: yes.) (open)
- Q-DIA-5: Does the human format wrap long source lines, or truncate them with a marker? (open)