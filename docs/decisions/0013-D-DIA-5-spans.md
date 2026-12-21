# D-DIA-5 — Spans

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20  
**Supersedes:** —  
**Superseded by:** —  

## Context

Spans are the foundational data structure for diagnostics; they must be precise, consistent, and support both human and machine consumers without introducing footguns.

## Options considered

1. **Minimal spans (file only).** No per-token spans.  
   - *Cons:* No precise location, impossible to implement D-DIA-1/4.  
2. **Full per-token line/column spans.**  
   - *Cons:* Heavy, complicates HIR/MIR lowering, may introduce footguns.  
3. **Proposed: per-token byte-offset spans + file_id, half-open intervals, Span.dummy sentinel, HIR/MIR propagation, nyx fix guard.**  
   - *Pros:* Precise, low-overhead, supports all D-DIA-1/4 requirements, aligns with D-CMP-3, prevents footguns.  
   - *Cons:* Slightly more complex span handling, requires compiler modifications.

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Every token and AST node carries a span of byte offsets into its source file, plus a file id. Spans from compile-time expansion carry a chain: the span in the expanded code and the span of the `comptime` call that produced it. Secondary spans point at related definitions (e.g. "first defined here").

**Span definition.** Half-open UTF-8 byte intervals `[start, end)` aligned to UTF-8 scalar boundaries; each span includes a `file_id` and an explicit `Span.dummy` sentinel for compiler-synthesized nodes and zero-span diagnostics (D-DIA-1/D-DIA-4), preventing bogus 0..0 offsets on real files.

**Human output.** Primary file snippet displayed with same-file secondary spans in the same snippet; secondary spans across files rendered as `note:` lines with `file:line:column` and `label`.

**JSON output (D-DIA-4).** Always emits full structured span objects for every file: `file`, `is_primary`, UTF-8 byte offsets `start`/`end`, 1-based `line`/`column` plus `end_line`/`end_column`, even for secondary spans in other files.

**Propagation.** Span information is preserved through HIR and MIR lowering (D-CMP-3 alignment); HIR and MIR nodes preserve source spans and expansion chains across passes, enabling exhaustiveness checks, union/optional narrowing, `?` error propagation, and bounds/overflow checks to emit diagnostics after AST parsing.

**Guard nyx fix (D-DIA-3).** `nyx fix` auto-applicable edits ("machine-applicable") must target user-written source spans; diagnostics originating inside comptime-expanded code may attach suggestions only when mapped cleanly to an unambiguous source span (otherwise downgrade to "maybe-incorrect" or advisory text).

## Consequences

- **Easier:** Precise, low-overhead spans enable deterministic diagnostics, accurate `nyx fix` edits, and reliable JSON output; HIR/MIR span preservation enables compiler checks without extra passes.
- **Harder:** Span handling must be carefully engineered to avoid overhead; half-open interval definition and sentinel span require compiler changes.
- **Foreclosed:** No text-only flattening in JSON; no unstructured spans; no unguarded `nyx fix` on comptime code; no broken span propagation in lowering.
- **Updates needed:** `15-diagnostics.md` D-DIA-5 section updated (completed); `0013-D-DIA-5-spans.md` created; `README.md` row added.

## Open questions

- Q-DIA-1: Does the compiler suggest fixes for type errors only, or also for borrow-like problems (use-after-free patterns it can see)? (open)
- Q-DIA-2: Is there an "explain this error" URL in the output, or only the code? (open)
- Q-DIA-3: How are warnings from dependencies handled — shown, hidden, or capped? (open)
- Q-DIA-4: Is there a way to snapshot-test diagnostics (golden files with spans) in the compiler's own test suite? (Proposal: yes.) (open)
- Q-DIA-5: Does the human format wrap long source lines, or truncate them with a marker? (open)
```

Now update README to include D-DIA-5 row.
<tool_call>
<function=shell>
<parameter=command>
cd /root/Workspace/nyx/docs && python3 <<'PYEOF'
with open('README.md', 'r') as f:
    lines = f.readlines()

# Find the D-DIA-4 row and insert D-DIA-5 after it
for i, line in enumerate(lines):
    if 'Diagnostic suggestion and fix modes:' in line and 'D-DIA-4' in line:
        # Insert D-DIA-5 row after this line
        diia5_row = "\n| 2026-12-20 | Spans: byte-offset per-token spans with file_id, half-open [start,end) intervals, Span.dummy sentinel, HIR/MIR propagation, nyx fix guard; exact spans for JSON, note: lines for secondary spans in human output | [15](../15-diagnostics.md) D-DIA-5 |"
        lines.insert(i+1, diia5_row)
        print("Inserted D-DIA-5 row")
        break

# Update cursor section to include D-DIA-5
for i, line in enumerate(lines):
    if '15-diagnostics.md' in line and 'D-DIA' in line and 'D-DIA-4' in line:
        # Insert D-DIA-5 accepted summary after D-DIA-4
        diia5_accepted = "\nD-DIA-5 accepted (spans: byte-offset per-token spans with file_id, half-open [start,end) intervals, Span.dummy sentinel, HIR/MIR propagation, nyx fix guard; exact spans for JSON; note: lines for secondary spans in human output) |"
        lines.insert(i+1, diia5_accepted)
        print("Updated cursor section with D-DIA-5")
        break

with open('README.md', 'w') as f:
    f.writelines(lines)

print("README updated with D-DIA-5 row")
PYEOF