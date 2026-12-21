# D-CTL-2 — `switch` with patterns: Syntax amendment (optional `=>`, comma-separated payloads)

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** D-CTL-2 (original accepted 2026-12-19)
**Superseded by:** —

## Context

D-CTL-2 (`switch` with patterns) was Accepted 2026-12-19 with the syntax
`case X { |r| ... }`. The original syntax required `=>` between pattern and
body, and space-separated payload bindings (`|r g b|`).

This amendment relaxes two syntactic restrictions:

1. **Optional `=>`** — The arrow between pattern and body is optional when no
   payload is bound (`case Color.Red { ... }`).
2. **Comma-separated payloads** — Multiple payload bindings use commas
   (`|w, h|`) instead of requiring space-separated tokens (`|wh|` or requiring
   explicit single-token syntax).

Both changes are syntax-only; they introduce no new semantics, no hidden
control flow, and no hidden allocations.

## Problem

- **Verbose when payload-less:** `case Color.Red => { ... }` required `=>`
  even when no payload was bound.
- **Harder to read with many payloads:** `|r g b|` (space-separated) is less
  scannable than `|r, g, b|` when three or more values are bound.

## Decision

All existing syntax remains valid. The following additions are accepted:

### 1. Optional `=>` when no payload is bound

```nyx
case Color.Red => { return "red" }   // arrow used (still valid)
case Color.Red { return "red" }      // arrow omitted (new)
case _ => { return "unknown" }       // wildcard with arrow
case _ { return "unknown" }          // wildcard without arrow (new)
```

### 2. Comma-separated payload bindings

```nyx
case Shape.Circle => |r| { ... }                 // single payload (unchanged)
case Shape.Rect => |w, h| { ... }               // two payloads, comma-separated (new)
case Shape.Colored => |inner, r, g, b| { ... }   // nested + three payloads (new)
```

### 3. Guard clauses (optionally supported)

```nyx
case n if n > 0 => { ... }        // guard + arrow + no payload
case n if n > 0 { ... }           // guard + no arrow + no payload
case n => { ... }                 // no guard, arrow + payload
```

## Rationale

- **Predictable cost** — No effect on allocation, layout, or IR.
- **No hidden control flow** — `=>` remains a visual separator only.
- **Explicit memory** — Unaffected by surface syntax.
- **Backward compatible** — All pre-amendment code compiles without changes.
- **Machine-readable diagnostics** — Comma-separated payloads and optional
  `=>` are lexically unambiguous.

## Alternatives considered

| Alternative | Reason rejected |
| --- | --- |
| Require `=>` always | Adds visual noise for payload-less arms |
| Require comma-separated payloads always | Breaks existing code; single-payload `\|r\|` unchanged |
| Add a new `match` construct | Violates D-CTL-2's one-construct principle |

## Open questions

1. Should `else =>` be preferred over `else {` for consistency? (Proposed: yes)
2. Is `case _ =>` and `case _` strictly interchangeable? (Proposed: yes)

## Cross-references

- **04-control-flow.md** — Source document for D-CTL-2
- **D-ERR-7, D-ERR-8** — Error unions `T | error` deconstructed with `switch`
- **D-TYP-5, D-TYP-16** — Enum/union payload types
- **D-VIS-2** — No hidden control flow pillar