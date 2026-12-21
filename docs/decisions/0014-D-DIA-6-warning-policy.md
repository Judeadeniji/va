# D-DIA-6 — Warning policy

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Warnings are a key part of the diagnostic surface. They provide feedback on code that is likely to be problematic but not necessarily an error. The warning policy must balance the need for early feedback with the need to avoid overwhelming developers with noise.

## Options considered

1. **Proposed: Warnings on by default for things that are almost always bugs (unused variable, unreachable code, unused `import` binding).**
   - *Pros:* Early detection of common issues; aligns with user expectations.
   - *Cons:* May generate noise for legitimate code; requires careful tuning.
2. **Alternative: Warnings off by default, only show on explicit request.**
   - *Pros:* Cleaner default experience; fewer distractions.
   - *Cons:* Users may miss important warnings; harder to enforce coding standards.
3. **Alternative: Warnings on by default, but with a preview period for new warnings.**
   - *Pros:* Balances noise and feedback; allows new warnings to be tested before becoming default.
   - *Cons:* More complex policy; requires careful management of preview set.
4. **Alternative: No warnings, only errors.**
   - *Pros:* Simplest policy; no noise.
   - *Cons:* Users may miss important warnings; less guidance for best practices.

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Warnings are on by default for things that are almost always bugs (unused variable, unreachable code, unused `import` binding). `-Werror` promotes all warnings to errors; `-Wno-<name>` disables one. `#[allow(unused)]` on a declaration suppresses a specific warning locally. A new warning ships in a "preview" set for one release before becoming default-on, so existing code does not break overnight.

## Why.

A warning that fires on correct code trains users to ignore warnings. The preview period is how the compiler earns the right to be noisy.