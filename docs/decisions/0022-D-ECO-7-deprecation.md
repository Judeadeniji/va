# D-ECO-7 — Deprecation

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20 
**Supersedes:** — 
**Superseded by:** — 

## Context
Deprecation is a transition mechanism that allows a feature to be phased out while giving users time to adapt. A deprecation warning must appear for at least one minor release, naming the replacement or migration path.

## Options considered
1. **Proposed:** Deprecation warning with one‑minor‑release lifetime, naming the replacement or migration path.  
   - *Pros:* Predictable upgrade path, clear migration guidance, minimal breakage risk.  
   - *Cons:* Requires careful wording; may need additional tooling for automated migration.

2. **Alternative:** Immediate removal in the same release.  
   - *Pros:* Simpler, no lingering deprecation warnings.  
   - *Cons:* Breaks existing code abruptly, increases migration burden, risks user frustration.

3. **Alternative:** No deprecation, only hard errors.  
   - *Pros:* Clear error signal.  
   - *Cons:* No migration path, forces immediate breaking change, may cause churn.

## Decision
**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) with amendment.** A deprecated item stays functional for at least one minor release after the deprecation warning appears, and the warning must name the replacement or migration path. Removal occurs only in a later major version or a later edition (post‑1.0) where the feature is hidden or removed via edition boundaries.

## Amendments
- **Pre‑1.0 (0.x) removal timeline:** A deprecated item remains available for at least one 0.x minor release (e.g., deprecated in 0.2.0, removable no earlier than 0.3.0).  
- **Post‑1.0 (1.0+) edition model:** Because breaking changes after 1.0 are shipped via coexisting opt‑in editions (D-ECO-5), deprecation may become a hard error in a later edition rather than a simple major‑version bump; the deprecation warning remains in earlier editions.  
- **Actionable diagnostics:** The deprecation warning must specify either a concrete replacement spelling or a clear migration rationale, and when the replacement is a mechanical 1‑to‑1 rewrite, attach a machine‑applicable `nyx fix` suggestion (D-DIA-3).  
- **#[deprecated(msg)] annotation & warning code:** Package authors use `#[deprecated(msg)]` with a stable warning code (e.g., `W0xxx`), and the same annotation is exposed to third‑party packages so ecosystem authors follow the same workflow as the standard library (D-DIA-2, D-DIA-6).  
- **Scoped suppression:** By default suppress deprecation warnings from third‑party dependencies, surfacing only those in the active workspace; provide a scoped suppression attribute for callers intentionally maintaining backward compatibility.

## Why
- Provides a predictable migration window, reducing surprise breakage.  
- Aligns deprecation semantics with the edition model (D-ECO-5) so that post‑1.0 breaking changes are handled via edition boundaries rather than arbitrary major‑version deletions.  
- Encourages tooling‑driven migration (nyx fix) and reduces manual effort.  
- Keeps the standard library and ecosystem consistent by exposing a common deprecation annotation and warning code.

## Consequences
- **Easier:** Users have a clear, time‑boxed migration path; tooling can automate many migrations; ecosystem stays stable during transitions.  
- **Harder:** Requires maintaining deprecation metadata, ensuring warnings are correctly scoped, and possibly extending the edition model to handle deprecation in later editions.  
- **Harder:** May increase the maintenance burden for the standard library and tooling to keep deprecation warnings up‑to‑date.

## Open questions
- **Q-ECO-1:** Is there a formal RFC process, and where do proposals live — `docs/decisions/` or a separate repository?  
- **Q-ECO-2:** What is the first release that promises source compatibility — 0.1, 0.5, or 1.0?  
- **Q-ECO-3:** Is there a second implementation goal (a compiler in Nyx itself, or an interpreter), and does the spec need to be written for it?  
- **Q-ECO-4:** How are security issues in the compiler and standard library handled?

## Open sub-questions (resolved)
- **Deprecation warning window:** Resolved (at least one minor release).  
- **Actionable diagnostics:** Resolved (warning must name replacement or migration path; attach nyx fix when mechanical).  
- **#[deprecated(msg)] annotation & warning code:** Resolved (expose annotation, stable warning code, scoped suppression).  

**Note:** All open sub-questions are now resolved.