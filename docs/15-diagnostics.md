# 15 — Diagnostics

**Status:** Working draft. Nothing here is ratified.

## Scope

What an error message looks like, how it is identified, how it is consumed by
machines, and what the policy is for warnings. Diagnostics are treated here as
a product surface with a budget, not as debug output.

## Message format

### D-DIA-1 — Diagnostic Output Formats (Human & JSON)

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Diagnostic output has two modes, selected by `--message-format`:

**Human format (default).**

```
error[E0308]: mismatched types
  --> main.va:12:24
   |
12 |     const count: u32 = total
   |                        ^^^^^ expected `u32`, found `i64`
   |
help: convert explicitly with `@int_cast(x)`
   |
12 |     const count: u32 = @int_cast(total)
   |                        ++++++++++++++
```

**Human Format Rules.**

 * Headline: First line is severity[CODE]: summary (error[E0308], warning[W0001]) with no trailing punctuation; it reads as a title.
 * Location & alignment: File path, 1-based line, and 1-based Unicode scalar column, with source snippet and caret span. Tabs expand to 4 spaces when rendering snippets and `\r` is stripped on CRLF files so caret/diff markers align reliably. Zero-span diagnostics (such as CLI or linker errors) omit the `-->` block.
 * Spans & children: At most one primary span (`^`), any number of secondary spans (`-`) with short labels, `note:` for context, and `help:` for an actionable fix (`+`/`-`).
 * Color independence: Respect NO_COLOR and non-TTY detection; caret and diff glyphs remain unambiguous without ANSI escape codes.

**Non-human format (`--message-format=json`).**

The canonical JSON schema is defined in **[D-DIA-4 — Machine-readable output](15-diagnostics.md#d-dia-4-machine-readable-output)** — a versioned NDJSON stream of `"schema": 1` records with exact spans (UTF-8 byte offsets, 1-based line/column plus `end_line`/`end_column`, `is_primary`, `label`) and structured edits inside `level: "help"` children (`applicability` tag plus `edits: [{ file, start, end, replacement }]`). Zero-span diagnostics emit `"spans": []`.

**Shared Rule.**

 * Deterministic ordering: Both human and JSON modes sort diagnostics deterministically by file path, start byte offset, severity, and code.

**Why.** The human format is conventional and works in terminals. The JSON format satisfies editors, LSP servers, CI pipelines, and LLM agents as first-class consumers per D-VIS-1 and the "compiler as a teacher" pillar, without forcing machine consumers to scrape the human format.

### D-DIA-2 — Error codes

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Every diagnostic has a stable code: `E` for errors,
`W` for warnings, `L` for lints. Codes are never reused and never renumbered.
`va explain E0308` prints the full explanation with examples, which is also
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
specification and is pinned to a compiler version — `va explain E0308` always
reports against the compiler binary's own registry.

**W vs L boundary.** `W` = probable bug or hazardous construct in valid code
(e.g. unreachable branch, discarded non-void value, suspicious shadowing).
`L` = style, clarity, or stricter idiom guidance (e.g. naming conventions,
redundant casts). When a warning or lint is promoted to an error via CLI or
config (`--deny W0104`), the diagnostic header keeps its original W/L code so
users still know which rule fired.

**Retired codes.** Codes are never deleted or recycled. Obsolete diagnostics are
marked `Retired` in the registry; `va explain` reports when the rule was
retired and points to any replacement code.

**Registry completeness.** CI validates that every emitted E/W/L code in the
compiler has a corresponding explain entry (with a minimal reproducible
example) in the test suite. Any code without an explain entry fails the build.

**Why.** A code is a searchable, linkable identifier. It also forces the
compiler team to decide whether a new error is genuinely new or a variant of an
existing one.

### D-DIA-3 — Suggestions and fixes
**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Suggestions carry machine-applicable replacement
spans, marked in the human output. `va check --fix` applies all machine-applicable
suggestions; `va check --fix --dry-run` shows the diff. Suggestions that would change
semantics (e.g. adding an @int_cast(x) that can panic) are marked "maybe
incorrect" and are not applied by default.
**Applicability gating.** Only semantics-preserving, guaranteed-valid patches
auto-apply under `va check --fix`. Suggestions that alter runtime behavior or can panic
are tagged "maybe-incorrect" and are skipped by default. Suggestions carrying
"has-placeholders" (template tokens that do not compile as-is) are never
applied by `va check --fix`, even with an opt-in flag.
**Atomic multi-span edits.** A single suggestion is an atomic list of
non-overlapping replacement spans — either all spans in a suggestion apply
together or none do. When two separate diagnostics emit overlapping spans,
`va check --fix` skips the conflicting edits and reports them rather than splicing
corrupted code.
**Convergence, boundaries, and dirty-tree safety.** `va check --fix` runs in a bounded
fixpoint loop (up to 4-5 passes) until no new machine-applicable fixes apply,
because fixing one diagnostic can unlock others. Edits are restricted to
workspace-owned source files; dependencies and `std` are never modified.
`va check --fix` refuses to modify files with uncommitted VCS changes unless
--allow-dirty is passed.
**Opting into maybe-incorrect fixes.** Pass --allow-maybe-incorrect to apply
semantics-changing suggestions such as @int_cast(x) and inspect the diff; "has-placeholders"
suggestions remain excluded even with this flag.
**Why.** `va check --fix` must never silently inject a runtime trap like @int_cast(x)
without explicit developer opt-in; separating semantics-preserving patches from
advisory suggestions is the exact right boundary for a low-footgun compiler.

### D-DIA-4 — Machine-readable output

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
This holds for every span, including secondary spans in other files. Editors
and agents get exact coordinates on remote locations (e.g. a declaration in
another module) without parsing prose notes. Zero-span diagnostics (CLI,
manifest, linker errors) emit `"spans": []`.

**Structured edits inside `level: "help"` children.** Each actionable suggestion
child carries:

* `applicability`: `"machine-applicable"` | `"maybe-incorrect"` | `"has-placeholders"` (matching D-DIA-3).
* `edits`: an atomic list of `{ "file", "start", "end", "replacement" }` objects,
  so multi-span and cross-file fixes (e.g. inserting an import and rewriting a
  call site) serialize unambiguously.

`help` children preserve the relative order of `note` and `help` items as
rendered in human output.

**Cross-reference.** This section is the single canonical definition of the
JSON schema; D-DIA-1 cross-references it here rather than repeating field names.

**Why.** Editors, CI annotators, and test harnesses all need this, and a
versioned schema means it can change without breaking them. Per D-VIS-1 and
the "compiler as a teacher" pillar, automated tools and AI agents are
first-class consumers: the JSON output must be complete enough that an agent
can locate, understand, and fix a diagnostic without scraping the human
format.

### D-DIA-5 — Spans

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Every token and AST node carries a span of byte offsets into its source file, plus a file id. Spans from compile-time expansion carry a chain: the span in the expanded code and the span of the `comptime` call that produced it. Secondary spans point at related definitions (e.g. "first defined here").

**Span definition.** Half-open UTF-8 byte intervals `[start, end)` aligned to UTF-8 scalar boundaries; each span includes a `file_id` and an explicit `Span.dummy` sentinel for compiler-synthesized nodes and zero-span diagnostics (D-DIA-1/D-DIA-4), preventing bogus 0..0 offsets on real files.

**Human output.** Primary file snippet displayed with same-file secondary spans in the same snippet; secondary spans across files rendered as `note:` lines with `file:line:column` and `label`.

**JSON output (D-DIA-4).** Always emits full structured span objects for every file: `file`, `is_primary`, UTF-8 byte offsets `start`/`end`, 1-based `line`/`column` plus `end_line`/`end_column`, even for secondary spans in other files.

**Propagation.** Span information is preserved through HIR and MIR lowering (D-CMP-3 alignment); HIR and MIR nodes preserve source spans and expansion chains across passes, enabling exhaustiveness checks, union/optional narrowing, `?` error propagation, and bounds/overflow checks to emit diagnostics after AST parsing.

**Guard va fix (D-DIA-3).** `va check --fix` auto-applicable edits ("machine-applicable") must target user-written source spans; diagnostics originating inside comptime-expanded code may attach suggestions only when mapped cleanly to an unambiguous source span (otherwise downgrade to "maybe-incorrect" or advisory text).

**Why.** Precise, consistent spans are the foundation for everything D-DIA-1 through D-DIA-4 build on: caret rendering, exact NDJSON coordinates, and structured edits all depend on knowing exactly where each token lives in the source. The half-open interval definition and `Span.dummy` sentinel prevent common footguns in lowering and code generation.

### D-DIA-6 — Warning policy

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Warnings are on by default for things that are almost always bugs (unused variable, unreachable code, unused `import` binding). `-Werror` promotes all warnings to errors; `-Wno-<name>` disables one. `#[allow(unused)]` on a declaration suppresses a specific warning locally. A new warning ships in a "preview" set for one release before becoming default-on, so existing code does not break overnight.

**Why.** A warning that fires on correct code trains users to ignore warnings. The preview period is how the compiler earns the right to be noisy.

### D-DIA-7 — Limits and behavior

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** At most 20 errors by default before the compiler stops
(`--error-limit`), because the 21st error is usually a cascade.

**`--error-limit=0` means unlimited.** Editors, LSP servers, `--message-format=json`
agents (D-DIA-4), and `va check --fix` (D-DIA-3) can collect full diagnostics in one
pass without truncation. Warnings and lints (W/L) do not count toward
`--error-limit` unless promoted to errors via `-Werror` or `--deny`. When
truncated, the compiler emits a clear closing line (e.g.
`aborting due to 20 errors; pass --error-limit=0 to show all`).

**Color mode.** `--color=auto|always|never` — all three modes are supported.
Precedence is locked: explicit CLI `--color` flag > non-empty `NO_COLOR`
environment variable > `CLICOLOR_FORCE` > TTY detection. `--message-format=json`
never embeds ANSI escape codes inside JSON payloads even if `--color=always`
is passed.

**Exit codes.** CLI exit behavior is deterministic so scripts and CI do not
rely on ad-hoc codes: `0` when zero errors occur (even if warnings/lints were
emitted); `1` when any error (or promoted warning/lint) is emitted; `2` for
invalid CLI usage or an internal compiler error (ICE).

**Why.** Cascade errors bury the real one. A limit is a feature, but the limit
must be overrideable for tooling, and color/exit-code behavior must be
predictable enough that editors and CI pipelines can rely on it.

## Open questions

- **Q-DIA-1** (Closed 2026-12-20 by D-DIA-3, D-DIA-4) Does the compiler suggest fixes for type errors only, or
  also for borrow-like problems (use-after-free patterns it can see)?
- **Q-DIA-2** (Closed 2026-12-20 by D-DIA-2) Emit the stable code and
  offline `va explain` documentation, not an embedded URL.
- **Q-DIA-3** (Closed 2026-12-20 by D-DIA-6, D-ECO-7) Suppress
  deprecation/warning noise from third-party dependencies by default;
  surface only workspace code.
- **Q-DIA-4** (Closed 2026-12-20 by D-ECO-1) Standardize golden
  `.stderr` / `.json` diagnostic snapshots in `spec/tests/`, normalized
  against relative paths.
- **Q-DIA-5** (Closed 2026-12-20 by D-DIA-1) Truncate long source lines
  with an ellipsis marker centered on the primary span.

## Cross-references

- Error codes for panics and runtime failures: [17 Runtime](17-runtime.md).
- Lint rule IDs and configuration: [14 Tooling](14-tooling.md).
- Suggestion application and the `fix` command: [14 Tooling](14-tooling.md).
