# D-ECO-3 — Examples corpus

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20  
**Supersedes:** —  
**Superseded by:** —  

## Context

The examples corpus is a critical part of the ecosystem, providing runnable programs that serve both as documentation and as acceptance tests for new language features and standard library features.

## Options considered

1. **Proposed:** `examples/` at package root, dual-mode execution (debug and release-safe), CI enforcement of zero warnings, deterministic output, external consumer visibility, dual role as docs and tests, cross-target CI behavior.
   - *Pros:* Ensures examples stay in sync with compiler; dual-mode testing catches optimization bugs; documents public API; prevents doc rot; enables automated testing.
   - *Cons:* Requires CI infrastructure; requires disciplined example writing; may increase CI load.

2. **Alternative:** No dedicated examples directory; examples embedded in docs or std lib.
   - *Pros:* Simpler repo layout.
   - *Cons:* Harder to maintain; harder to enforce consistency; harder to run automated tests.

3. **Alternative:** No dual-mode execution; only debug mode.
   - *Pros:* Simpler CI.
   - *Cons:* Misses release-safe bugs; examples may not reflect real user experience.

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) with amendment.** `examples/` is located at the package root (same level as `src/`, `vendor/`, `docs/`). The directory supports both single-file examples (e.g., `examples/hello.nyx`) and subdirectory examples (e.g., `examples/web_server/main.nyx` with helper modules). The examples must compile and execute in both debug and release-safe modes, with zero warnings (D-DIA-6), deterministic output, and external consumer visibility (pub only). CI verifies compilation and execution on native targets; on foreign targets (D-CMP-5), only compilation is verified. Exhaustive edge cases and error code expectations are handled in spec/tests/ (D-ECO-1).

## Why

A dedicated, well-structured examples corpus ensures that language features and standard library features are demonstrated correctly, prevents documentation rot, and provides a reliable test suite for the compiler and tooling.

## Consequences

- **Easier:** Examples stay in sync with compiler behavior; dual-mode testing catches optimization bugs; documentation stays accurate; external visibility ensures real-world usage patterns.
- **Harder:** Requires disciplined example writing; CI infrastructure must support dual-mode builds and deterministic output; external visibility enforcement requires careful package design.
- **Harder:** Cross-target CI must be carefully configured to avoid unnecessary compilation on foreign targets.
- **Harder:** Ensuring zero warnings and deterministic output requires rigorous example design and testing practices.

## Open questions

- **Q-ECO-1:** Is there a formal RFC process, and where do proposals live — `docs/decisions/` or a separate repository?
- **Q-ECO-2:** What is the first release that promises source compatibility — 0.1, 0.5, or 1.0?
- **Q-ECO-3:** Is there a second implementation goal (a compiler in Nyx itself, or an interpreter), and does the spec need to be written for it?
- **Q-ECO-4:** How are security issues in the compiler and standard library handled?

## Open sub-questions (resolved)

- **Directory layout:** Lock examples/ at package root (alongside src/ and vendor/) as a standard convention; support both single-file and subdirectory examples.
- **Consumer visibility:** Enforce external consumer visibility (pub only) for example code.
- **CI enforcement:** Zero warnings and deterministic output required for CI verification.

**Note:** All open sub-questions are now resolved.