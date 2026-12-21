# D-ECO-9 — Governance

**Status:** Accepted (user-ratified 2026-12-21, amended)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

The governance model determines who decides on proposals, how they are reviewed, and how decisions are recorded. During the `0.x` cycle, Nyx operates as a small project with a single Project Lead and no formal maintainer council, so the process needs to match that reality while keeping a strict gate on normative changes.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Project Lead (BDFL) with unified decision records** (selected, amended) | The Project Lead holds ratification authority during `0.x`. Proposals and ratified decisions use a single unified lifecycle in `docs/decisions/`. | Matches actual `0.x` contributor reality; simple and fast; no duplicate numbering between RFCs and decision records. | Concentrates review and ratification bandwidth in the Project Lead; needs a follow-up amendment when a maintainer team forms. |
| **B — Small rotating maintainer team with RFCs** | 2–3 maintainers share ownership, proposals use separate `RFC-<n>` documents, with two-thirds supermajority voting and 10-day auto-reject timers. | Broader input and resilience. | Premature overhead for `0.x`; duplicates numbering and artifacts. |
| **C — Ad-hoc PR decisions** | Decisions made in pull requests without formal decision records or conformance gates. | Lowest process overhead. | High risk of spec drift and unrecorded rationale. |

## Decision

**Accepted (user-ratified 2026-12-21, amended).** During the `0.x` cycle, Nyx operates under a **Project Lead (BDFL)** governance model with sole ratification authority over `docs/decisions/` and normative language changes. Proposals and ratified decisions use a single unified file lifecycle in `docs/decisions/`, eliminating separate `RFC-<n>` documents.

### Rules

- **Unified decision lifecycle (`D-<AREA>-<n>`):** Separate `RFC-<n>-<title>` documents are eliminated. Every proposal is submitted as a pull request adding `docs/decisions/000N-D-<AREA>-<n>-<title>.md` (with summary, options considered, rationale, and impact analysis) marked `Status: Proposed`. Upon ratification, the same file is updated in place to `Status: Accepted` (or `Status: Rejected` / `Status: Superseded`).
- **Ratification authority (`0.x`):** The Project Lead holds final ratification authority during `0.x`. Multi-maintainer supermajority thresholds, fixed 5-day review SLAs, and automatic time-based rejections are omitted; proposals remain open until explicitly accepted, amended, deferred, or rejected.
- **Council scale-up trigger (`1.0+`):** Once Nyx reaches `1.0` or sustains at least three active core maintainers, governance may be amended via a `D-ECO` record to establish a maintainer council and formal voting rules.
- **Normative change gate (Closes Q-ECO-1):** All proposals live in `docs/decisions/`. No normative change to the language, compiler, or standard library may merge without three artifacts: (1) an accepted `D-<AREA>-<n>` record, (2) updated specification text, and (3) executable conformance test cases.
- **Security disclosure (Closes Q-ECO-4):** A root `SECURITY.md` defines a private vulnerability reporting channel. Confirmed vulnerabilities ship as patch releases accompanied by published security advisories.
- **Brand and fork policy (Closes Q-ECO-5):** The "Nyx" name and official logo are reserved for the official language distribution and core tooling. Forks and derivatives must retain upstream attribution and distinguish themselves from official releases. Formal trademark registration is deferred until `~1.0`.
- **Root governance file:** A concise `GOVERNANCE.md` at the repository root (linked from `README.md`) summarizes this `0.x` workflow and points to `docs/decisions/`.

## Why

Aligns governance with actual `0.x` contributor reality, avoids duplicating numbering across separate RFC and decision-record files, and preserves strict spec-and-conformance gates on every normative change.

## Consequences

- **Easier:** Clear ownership and a transparent, lightweight review process; proposals and decisions share one file lifecycle, making review and approval predictable.
- **Harder:** Concentrates review and ratification bandwidth in the Project Lead during `0.x`, requiring a follow-up governance amendment if/when a multi-maintainer team forms at `1.0+`.

## Open questions

- **Q-ECO-1** (Closed 2026-12-20 by D-ECO-9) Proposals live in the main repository under `docs/decisions/`; any change touching normative semantics requires a decision record plus `spec/` text and conformance cases (D-ECO-1) before merge.
- **Q-ECO-2** (Closed 2026-12-20 by D-ECO-5) 1.0 is the first release that promises long-term source compatibility.
- **Q-ECO-3** (Closed 2026-12-20 by D-CMP-8, D-ECO-1) OCaml stays as the reference implementation through 1.0; the spec defines the contract for a second implementation.
- **Q-ECO-4** (Closed 2026-12-20 by D-ECO-9) Publish a root SECURITY.md pointing to a private reporting channel; security and soundness fixes ship as patch releases with machine-readable advisories.
- **Q-ECO-5** (Closed 2026-12-20 by D-ECO-9) The "Nyx" name and official logo are reserved for unmodified official toolchain releases; forks, packages, and educational content may reference Nyx with attribution. Formal registration deferred until approaching 1.0.

## Open sub-questions (resolved)

- **Q-ECO-8-1 — Ownership & release schedule:** `nyx lsp` ships in the main toolchain release train; tree-sitter-nyx and the reference VS Code extension release alongside compiler minor and edition updates.
- **Q-ECO-8-2 — Community editor support:** Publish standard `queries/` (highlights.scm, locals.scm, textobjects.scm), document the stdio `nyx lsp` entrypoint, and validate tree-sitter-nyx against `spec/tests/` in CI.
- **Q-ECO-8-3 — Licensing:** License tree-sitter-nyx, `nyx lsp`, and the reference VS Code extension under permissive OSI terms (MIT / Apache-2.0) so both open-source and proprietary editors can bundle them freely.

**Note:** All open sub-questions are now resolved.
