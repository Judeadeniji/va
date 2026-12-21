# D-DIA-4 — Machine-readable output

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Diagnostics are a product surface, not debug output. Editors, CI pipelines,
and AI agents need a machine-readable channel that is complete enough to
locate, understand, and fix a diagnostic without scraping the human terminal
format. The JSON output must be streamable, versioned, and exact in coordinates
so automated consumers never choke on prose.

## Options considered

1. **Human only (rustc-style).** Terminal rendering by default.
   - *Cons:* Forces machine consumers to scrape text.
2. **Human + JSON (NDJSON).** `--message-format=json` emits one JSON object
   per diagnostic line (JSON Lines) with a versioned schema.
   - *Pros:* Deterministic; streamable; complete enough for tooling.
   - *Cons:* Duplicate output surface.
3. **Single JSON stream for everything.** No human format.
   - *Cons:* Loses the terminal UX that works well for humans.

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `--message-format=json` emits one JSON object per
diagnostic on stdout, with a versioned schema `"schema": 1`.

**Streaming NDJSON.** One self-contained JSON object per line, newline-delimited,
with zero interleaved human prose so consumers can stream diagnostics
incrementally as passes complete. `stdout` writes only valid NDJSON — any
progress messages or subprocess output go to `stderr`.

**Schema.** Top-level: `schema` (integer version), `severity`, `code`,
`message`, `spans`, `children`.

**Structured spans (full coordinates, no text-only flattening).** Every span
emits a full structured location object: `file`, `is_primary`, UTF-8 byte
offsets `start`/`end`, and 1-based `line`/`column` plus `end_line`/`end_column`.
This holds for every span, including secondary spans in other files.
Zero-span diagnostics (CLI, manifest, linker errors) emit `"spans": []`.

**Structured edits inside `level: "help"` children.** Each actionable
suggestion child carries:

* `applicability`: `"machine-applicable"` | `"maybe-incorrect"` | `"has-placeholders"` (matching D-DIA-3).
* `edits`: an atomic list of `{ "file", "start", "end", "replacement" }` objects, so multi-span and cross-file fixes serialize unambiguously.

**Cross-reference.** This section is the single canonical definition of the
JSON schema; D-DIA-1 cross-references it here rather than repeating field names.

**Why.** Editors, CI annotators, and test harnesses all need this, and a
versioned schema means it can change without breaking them. Per D-VIS-1 and
the "compiler as a teacher" pillar, automated tools and AI agents are
first-class consumers.

## Consequences

- **Easier:** Machine consumers get a stable, streamable channel with exact
  coordinates; stdout purity means line-by-line parsers never choke.
- **Harder:** Schema must be maintained and versioned; span fields for every
  span add data volume; edits arrays add structure to help children.
- **Foreclosed:** Text-only JSON (no structured spans); single output mode;
  non-NDJSON JSON emission on stdout.
- **Updates needed:** `15-diagnostics.md` D-DIA-4 section updated (completed);
  D-DIA-1 cross-reference added; `0012-D-DIA-4-machine-readable-output.md` created.

## Open questions

- Q-DIA-1: Does the compiler suggest fixes for type errors only, or also for borrow-like problems (use-after-free patterns it can see)? (open)
- Q-DIA-2: Is there an "explain this error" URL in the output, or only the code? (open)
- Q-DIA-3: How are warnings from dependencies handled — shown, hidden, or capped? (open)
- Q-DIA-4: Is there a way to snapshot-test diagnostics (golden files with spans) in the compiler's own test suite? (Proposal: yes.) (open)
- Q-DIA-5: Does the human format wrap long source lines, or truncate them with a marker? (open)