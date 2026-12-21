# D-DIA-1 — Diagnostic Output Formats (Human & JSON)

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Diagnostics are a product surface, not debug output. Editors, LSP servers, CI
pipelines, and LLM agents need a machine-readable channel; terminals need a
conventional human-readable one. Both formats must be deterministic, so
automated tools never scrape the human format.

## Options considered

1. **Human format only (rustc-style).** Terminal rendering by default.
   - *Pros:* Familiar, low surface.
   - *Cons:* Forces machine consumers to scrape text.
2. **Human + JSON (NDJSON).** `--message-format=json` emits one JSON object per
   diagnostic line (JSON Lines), versioned schema, exact spans, and structured
   edit applicability.
   - *Pros:* Deterministic; streamable; actionable by tools; versioned schema
     allows evolution without breaking consumers.
   - *Cons:* Duplicate output surface; more schema to maintain.

## Decision

**Dual-mode output contract.** Human-readable terminal rendering by default,
and deterministic NDJSON (one JSON object per diagnostic line) for editors,
LSP servers, CI pipelines, and LLM agents.

**Human format rules.**
 * Headline: severity[CODE]: summary, no trailing punctuation; reads as a title.
 * Location & alignment: file, 1-based line, 1-based Unicode scalar column, source
   snippet and caret span. Tabs expand to 4 spaces; `\r` stripped on CRLF files.
 * Spans & children: at most one primary span, any number of secondary spans;
   `note:` for context, `help:` for an actionable fix.
 * Color independence: respect NO_COLOR and non-TTY detection.

**JSON format (`--message-format=json`).**
 * Streaming NDJSON: one self-contained JSON object per line; no interleaved
   human prose.
 * Versioned schema: top-level `schema` (integer version) plus severity, code, message,
   spans, notes, and suggestions.
 * Exact spans: file, UTF-8 byte offsets (`byte_start`, `byte_end`), 1-based
   line/column, `is_primary`, and `label`.
 * Structured edits: machine-applicable `help:` fixes include replacement
   spans and an explicit applicability tag (`"machine-applicable"`,
   `"maybe-incorrect"`, `"has-placeholders"`).

**Shared rule.** Deterministic ordering: both modes sort diagnostics by file
path, start byte offset, severity, and code.

**Why.** The human format is conventional and works in terminals. The JSON
format satisfies editors, LSP servers, CI pipelines, and LLM agents as
first-class consumers per D-VIS-1 and the "compiler as a teacher" pillar.

## Consequences

- **Easier:** Machine consumers get a stable, streamable channel; terminals
  keep the familiar format.
- **Harder:** Two output surfaces to maintain; schema versioning obligation
  for the JSON format; span/annotation rules must be exact.
- **Foreclosed:** Only one output mode; parsing the human format for machine
  use; no NDJSON output.
- **Updates needed:** `15-diagnostics.md` D-DIA-1 section updated (completed);
  `0009-D-DIA-1-diagnostic-output-formats.md` created; `README.md` row added.

## Open questions

- Q-DIA-1: Does the compiler suggest fixes for type errors only, or also for
  borrow-like problems (use-after-free patterns it can see)?
- Q-DIA-2: Is there an "explain this error" URL in the output, or only the code?
- Q-DIA-3: How are warnings from dependencies handled — shown, hidden, or capped?
- Q-DIA-4: Is there a way to snapshot-test diagnostics (golden files with spans)
  in the compiler's own test suite? (Proposal: yes, and it is the main defense
  against message regressions.)
- Q-DIA-5: Does the human format wrap long source lines, or truncate them
  with a marker?