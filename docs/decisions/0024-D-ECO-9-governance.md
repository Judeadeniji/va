# D-ECO-9 — Governance

**Status:** Accepted (2026-12-20)  
**Date:** 2026-12-20  
**Supersedes:** —  
**Superseded by:** — 

## Context

The governance model determines who decides on proposals, how they are reviewed, and how decisions are recorded. A clear, transparent process is needed to ensure the Nyx language evolves in a predictable and community‑friendly manner.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Single maintainer** | One person owns the decision log and ratifies proposals. | Simple, low overhead, fast decisions. | Risk of bias, single point of failure, limited community input. |
| **A — Small team** | 2–3 maintainers share ownership of the decision log, rotate responsibilities, and vote on proposals. | Balanced perspective, broader community input, resilience. | Slightly higher coordination overhead. |
| **A — Formal RFC process** | Proposals must be submitted as formal RFC documents, undergo a structured review (e.g., community review, formal vote), and are ratified by a defined body (e.g., a small team). | Formal, transparent, aligns with many open‑source projects, encourages thorough review. | More procedural overhead, slower turnaround, may deter casual contributors. |

## Decision

**Accepted (2026‑12‑20) with amendment.** A small, rotating team (2–3 maintainers) will manage the public decision log in `docs/decisions/` and ratify proposals. Proposals must be submitted as RFC‑style documents (e.g., `RFC-1‑<title>.md`) that include a summary, rationale, impact analysis, and a “status” field (Proposed, Accepted, Rejected, Superseded). The team reviews proposals within 5 business days, provides feedback, and votes. A two‑thirds supermajority is required for acceptance; a simple majority is sufficient for rejection. Accepted proposals are assigned a decision ID (e.g., `D‑ECO‑9‑<n>`) and recorded in the “Settled so far” table.

## Amendments

1. **Governance model** – Adopt a small rotating team (2–3 maintainers) with a public decision log in `docs/decisions/`; proposals must be submitted as RFC‑style documents (RFC‑<n> title) with a status field (Proposed, Accepted, Rejected, Superseded).  
2. **Submission & review** – Proposals are reviewed within 5 business days; the team provides feedback and votes (two‑thirds supermajority for acceptance, simple majority for rejection).  
3. **Versioning & transparency** – All proposals, feedback, and voting records are published in `docs/decisions/`; a summary page `governance.md` is maintained and linked from the README.  
4. **Timeline** – Proposals are reviewed within 5 business days; if no response after 10 days, the proposal is auto‑rejected.  

## Consequences

- **Easier:** Clear ownership and transparent review process; proposals are structured, making review and approval more predictable.  
- **Harder:** Requires coordination among maintainers and adherence to a formal submission process, which may slow down rapid proposals.  
- **Harder:** Maintaining a small team and ensuring participation may be challenging over time.

## Open questions

- **Q‑ECO‑1** (Closed 2026-12-20 by D-ECO-9) Proposals live in the main repository under `docs/decisions/`; any change touching normative semantics requires a decision record plus `spec/` text and conformance cases (D-ECO-1) before merge.
- **Q‑ECO‑2** (Closed 2026-12-20 by D-ECO-5) 1.0 is the first release that promises long-term source compatibility.
- **Q‑ECO‑3** (Closed 2026-12-20 by D-CMP-8, D-ECO-1) OCaml stays as the reference implementation through 1.0; the spec defines the contract for a second implementation.
- **Q‑ECO‑4** (Closed 2026-12-20 by D-ECO-9) Publish a root SECURITY.md pointing to a private reporting channel; security and soundness fixes ship as patch releases with machine-readable advisories.
- **Q‑ECO‑5** (Closed 2026-12-20 by D-ECO-9) The "Nyx" name and official logo are reserved for unmodified official toolchain releases; forks, packages, and educational content may reference Nyx with attribution. Formal registration deferred until approaching 1.0.

## Open sub‑questions (resolved)

- **Q‑ECO‑8‑1 — Ownership & release schedule:** `nyx lsp` ships in the main toolchain release train; tree‑sitter‑nyx and the reference VS Code extension release alongside compiler minor and edition updates.  
- **Q‑ECO‑8‑2 — Community editor support:** Publish standard `queries/` (highlights.scm, locals.scm, textobjects.scm), document the stdio `nyx lsp` entrypoint, and validate tree‑sitter‑nyx against `spec/tests/` in CI.  
- **Q‑ECO‑8‑3 — Licensing:** License tree‑sitter‑nyx, `nyx lsp`, and the reference VS Code extension under permissive OSI terms (MIT / Apache‑2.0) so both open‑source and proprietary editors can bundle them freely.  

**Note:** All open sub‑questions are now resolved.