# Package migration notes

How package layout and `va.toml` changed, and what to change in a
package written against the old forms. The book, chapter 10, teaches
the current forms; this file is the before-and-after list.

## Layout

- Convention now: entry beside `va.toml` (`main.va` for a program,
  `lib.va` for a library), implementation modules in `src/`.
  `va new` and `va init` create this layout.
- Flat directories still work. Layout is convention, not enforced.
- There is no `src/main.va` or `src/lib.va` default. Without
  `entry`/`bin`, only the convention entry beside `va.toml` applies:
  `main.va`, `lib.va`, then `index.va`. A package whose only entry
  sits under `src/` must name it explicitly, `bin = "src/main.va"`
  or `entry = "src/lib.va"`, or move it beside the manifest. More
  than one possible convention entry warns today and becomes an
  error in VA 0.2.0; set `entry` (and `bin` for the program) to
  pick one.

## Manifest keys

- `entry` is the module other packages import. `bin` is the
  executable root. They can be different files in one package.
  Without `bin`, the entry is the executable only when it defines
  `main`; otherwise the package is library-only.
- `entry` under a `[package]` table is deprecated. It warns today;
  run `va check --fix va.toml` to move it to the root table.
- Unknown keys warn with a spelling suggestion. Tool keys starting
  with `x-` are ignored. The manifest is parsed as real TOML, so
  duplicate keys and tables are errors naming line and column.

## Dependencies and aliases

- `[dependencies]` is for third-party and local packages only.
  Standard library packages need no declaration: `@import("mem")`
  resolves by name, and a dependency entry named like a standard
  library package is an error. Remove such entries.
- A dependency key is an alias local to your manifest and may differ
  from the package's own name. Imports reach the dependency's entry
  only, never files inside it; reaching inside warns today and
  becomes an error in VA 0.2.0.
- `[alias]` is separate import shorthand for a package, module, or
  folder. The target keeps its identity; only the spelling changes.
  An alias may not shadow a standard library name or collide with a
  dependency name.

## Linking

- The section is `[link]`, holding `libs` today. `[native]` is an
  error naming the fix. Rename the section; there is no alias.
- Dependency packages' `[link]` entries are honored, not only the
  root package's.
- Assembly files and prebuilt objects under `[link]` are planned,
  not implemented.

## Methods

- Owner-prefixed functions are not method definitions. Write
  owner-qualified definitions, `pub fn Arena.reset(self: *Arena)`,
  and call them with receiver syntax. `va check --fix` converts unambiguous
  legacy `pub(package)` cases and leaves ambiguous helpers for manual
  conversion.
- `pub(package)` no longer exists. A declaration or method other
  modules in the package need is `pub` (the entry controls what other
  packages can name); a field other modules in the package need is
  unmarked, because unmarked fields are package-visible.

## Checking a migration

1. `va package --json` prints the resolved root, entry, and bin.
2. `va check` with no warnings: unknown keys, deprecated forms, and
   ambiguous entries all warn before they become errors.
3. `va update` re-resolves dependencies and rewrites `va.lock`;
   commit the lockfile.
4. `va publish --dry-run` lists exactly the files that would ship.
