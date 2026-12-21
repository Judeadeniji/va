# D-DIA-2 — Error codes

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Diagnostics need stable, searchable, linkable identifiers so that CI
suppression configs, historical search results, `nyx explain`, and website
documentation all refer to the exact same rule. Codes must never be reused or
renumbered to avoid breaking external references. The system needs to cover
errors, warnings, and lints with clear boundaries between them and a plan for
retiring obsolete codes without breaking consumers.

## Options considered

1. **Stable codes without area grouping.** Every diagnostic gets an opaque
   code that never changes.
   - *Pros:* Simple; codes never collide.
   - *Cons:* No structure; harder to reason about code space exhaustion; harder
     to find related diagnostics.
2. **Area-grouped codes with overflow blocks.** Codes grouped into
   E00xx/E01xx/… ranges with E90xx+ overflow blocks per area.
   - *Pros:* Structure makes diagnostics browseable; overflow prevents exhaustion;
     mis-categorization is avoided.
   - *Cons:* Slightly more complex resolver logic; range table must be pinned.
3. **Recyclable codes.** Codes can be reassigned when diagnostics change.
   - *Pros:* Flexible.
   - *Cons:* Breaks CI suppression configs, historical search, `nyx explain`
     links, and website documentation — explicitly rejected.

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Every diagnostic has a stable code: `E` for errors,
`W` for warnings, `L` for lints. Codes are never reused and never renumbered.
`nyx explain E0308` prints the full explanation with examples, which is also
what the website shows.

**Code ranges.** Codes are grouped by area using 4-digit codes (0000–9999):

| Area | Range | Contents |
| --- | --- | --- |
| E00xx | E0000–E0099 | CLI, manifest, package resolution |
| E01xx | E0100–E0199 | Lexer, parser |
| E02xx | E0200–E0299 | Modules, name resolution |
| E03xx | E0300–E0399 | Types, narrowing |
| E04xx | E0400–E0499 | Safety, liveness, no-undefined, no-NaN |
| E05xx | E0500–E0599 | MIR, lowering, FFI |
| E90xx+ | E9000+ | Reserved overflow blocks for each area |

No area runs out of numbers: when an area's block fills, new codes are drawn
from the matching `E90xx+` overflow block. The range table lives in the
specification and is pinned to a compiler version — `nyx explain E0308` always
reports against the compiler binary's own registry.

**W vs L boundary.** `W` = probable bug or hazardous construct in valid code
(e.g. unreachable branch, discarded non-void value, suspicious shadowing).
`L` = style, clarity, or stricter idiom guidance (e.g. naming conventions,
redundant casts). When a warning or lint is promoted to an error via CLI or
config (`--deny W0104`), the diagnostic header keeps its original W/L code so
users still know which rule fired.

**Retired codes.** Codes are never deleted or recycled. Obsolete diagnostics are
marked `Retired` in the registry; `nyx explain` reports when the rule was
retired and points to any replacement code.

**Registry completeness.** CI validates that every emitted E/W/L code in the
compiler has a corresponding explain entry (with a minimal reproducible
example) in the test suite. Any code without an explain entry fails the build.

**Why.** A code is a searchable, linkable identifier. It also forces the
compiler team to decide whether a new error is genuinely new or a variant of an
existing one.

## Consequences

- **Easier:** CI suppression configs, historical search results, and `nyx
  explain` all remain valid across compiler versions; area grouping makes
  code space manageable; W/L boundary is crisp.
- **Harder:** Range table must be maintained and pinned per compiler version;
  CI must validate registry completeness; retired codes need tracking.
- **Foreclosed:** Codes are never deleted, recycled, or renumbered; no
  ungrouped opaque codes; W/L distinction is fixed.
- **Updates needed:** `15-diagnostics.md` D-DIA-2 section updated (completed);
  `0010-D-DIA-2-error-codes.md` created; `README.md` D-DIA-2 row added.

## Open questions

- Q-DIA-1: Does the compiler suggest fixes for type errors only, or also for
  borrow-like problems (use-after-free patterns it can see)? (open)
- Q-DIA-2: Is there an "explain this error" URL in the output, or only the
  code? (open)
- Q-DIA-3: How are warnings from dependencies handled — shown, hidden, or
  capped? (open)
- Q-DIA-4: Is there a way to snapshot-test diagnostics (golden files with
  spans) in the compiler's own test suite? (Proposal: yes.) (open)
- Q-DIA-5: Does the human format wrap long source lines, or truncate them
  with a marker? (open)