# 0091: Plain integer arithmetic is checked in every build mode

Status: accepted and implemented 2026-12-30 (user ruling, Option B).

## Decision

Plain integer arithmetic has identical overflow semantics in all
four build modes: debug, release-safe, release-small, and
release-fast.

- Checked: `+`, `-`, `*`, the compound forms `+=`, `-=`, `*=`,
  unary negation, vector lanes, and integer reduction nodes panic
  on overflow in every mode.
- Wrapping: `+%`, `-%`, `*%` wrap at the integer boundary in every
  mode, unchanged.
- Saturating: `+|`, `-|`, `*|` and their compound forms clamp to
  the integer minimum or maximum in every mode, unchanged.
- Division and remainder are checked only: `/`, `%`, `/=`, and
  `%=` panic in every mode on a zero divisor and on an
  unrepresentable result (signed minimum divided or remaindered
  by -1). There are no wrapping or saturating division or
  remainder variants. Compile-time evaluation fails on the same
  conditions, including narrow widths.
- Bounds checks, invalid shift counts, and `@int_cast` overflow
  panic in every mode, unchanged.
- `debug_assert` is still stripped in release-fast, and
  optimization levels are unchanged: release-fast stays the most
  aggressive optimizer setting. That, plus debug information, is
  what build modes trade. They do not trade arithmetic meaning.
- No build-mode declaration, module attribute, or function-level
  opt-in re-enables implicit wrapping. Performance work that needs
  wrapping arithmetic writes the wrapping operator at the site,
  where a reader can see it.
- Checked-result operations (`math.checked_add` and friends,
  returning an optional) remain a library concern, separate from
  the three operator contracts. No fourth operator family.

This supersedes the overflow part of the earlier build-mode tables
(decision 0004 and the compilation chapter), which said release-fast
wraps on overflow and drops bounds checks. Bounds checks were
already retained in release-fast under D-SAF-10; the tables were
stale on that point and are corrected with this decision. The
no-UB promise for safe code is still not fully met; nothing here
changes that status, and the manual-memory and approximate-math
caveats stand unchanged.

## Why

A build mode should not silently change the meaning of a program.
Before this ruling, the same source and input panicked in debug
and produced a wrapped, wrong answer in release-fast. Wrapping is
defined behavior, so no undefined behavior was emitted, but the
wrong value could travel into a length, an index, or a balance.
Explicit wrapping operators already existed for the cases where
wrapping is intended, including the standard library's hashing and
alignment sites, so making plain arithmetic checked everywhere
costs an explicit operator at measured hot sites and buys one
semantics: tested behavior is shipped behavior.

## Consequences

- Arithmetic loops that relied on release-fast wrapping to
  vectorize now need `+%` (or a wider accumulator, or saturating
  operators) to recover that codegen, written at the site.
- Programs that overflowed silently in release-fast now panic with
  exit code 101, the same as in every other mode.
