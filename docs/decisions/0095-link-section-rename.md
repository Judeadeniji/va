# 0095: The manifest linking section is `[link]`, not `[native]`

Status: accepted 2026-12-30 (user ruling). Implemented for `libs`:
the compiler accepts `[link]`, honors dependency packages' entries,
and rejects `[native]` with an error naming the fix. `assembly` and
`objects` remain planned, not implemented.
This record amends the manifest spelling in
[0059](0059-D-MOD-12-build-hook.md); the no-build-script decision in
0059 stands.

## Decision

The `va.toml` section that declares everything linked into the
final binary is named `[link]`. It holds:

- `assembly`: assembly source files that belong to the package and
  that VA assembles itself. Assembly is package source, which is
  why the old name was rejected: `[native]` reads as external
  linked artifacts such as `.o` and `.so` files.
- `libs`: system libraries to link.
- `objects`: prebuilt object files, reserved for later. Naming the
  key here does not implement it.

Dependency packages' `[link]` entries are honored, not only the
root package's. A library that ships assembly or declares a system
library must not silently fail to link into the program that
depends on it.

The old `[native]` spelling gets no permanent alias. Once the
rename is implemented, `[native]` is a plain error naming the fix:
rename the section to `[link]`.

## Status today

Implemented for `libs`. The compiler parses `[link]` with a `libs`
key, collects libs from the root package and recursively from its
dependencies, and rejects `[native]` as a plain error naming the
fix, with no alias. `assembly` and `objects` keys are reserved by
this decision and not implemented; naming them does not make them
work. Mentions of `[native]` are historical only: the old name.

The zero-UB promise is not fully met yet; nothing here changes that
status.
