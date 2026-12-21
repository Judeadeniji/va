# Governance

Nyx is in its `0.x` design cycle and operates under a **Project Lead (BDFL)** model. The Project Lead holds final ratification authority over `docs/decisions/` and normative language changes.

## Decision process

- **One artifact per decision.** Proposals are pull requests adding `docs/decisions/000N-D-<AREA>-<n>-<title>.md` with a summary, options considered, rationale, and impact analysis, marked `Status: Proposed`.
- **Ratification updates in place.** The same file changes to `Status: Accepted` (or `Rejected` / `Superseded`) when ratified. There are no separate RFC documents.
- **No time-based expiry.** Proposals remain open until explicitly accepted, amended, deferred, or rejected.
- **Normative change gate.** No normative change to the language, compiler, or standard library merges without:
  1. an accepted `D-<AREA>-<n>` record,
  2. updated specification text, and
  3. executable conformance test cases.

## Scale-up

Once Nyx reaches `1.0` or sustains at least three active core maintainers, governance may be amended through a `D-ECO` record to establish a maintainer council and formal voting rules.

## Related documents

- Decision index and records: [`docs/README.md`](docs/README.md), [`docs/decisions/`](docs/decisions/)
- Security policy: [`SECURITY.md`](SECURITY.md)
- Governing decision: D-ECO-9 — [`docs/decisions/0024-D-ECO-9-governance.md`](docs/decisions/0024-D-ECO-9-governance.md)
