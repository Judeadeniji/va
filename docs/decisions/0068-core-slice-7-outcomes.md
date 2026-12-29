# Core slice 7 outcomes (2026-12-29)

Status record, not a language decision. Stdlib remains paused by user rule
until the core is stable and fully built; no stdlib package bodies exist.

Done in slice 7 (the six plumbing debts from slice 6):

- Cross-module metadata is carried properly: a lowered module exports
  member records (name, type, visibility, kind with binding kind,
  initializer, evaluated const value, struct fields and layout, enum
  variants, alias, re-export target). The synthetic alias metadata
  encoding is deleted. Array and record pub comptime consts work across
  modules, and re-export chains resolve for values, types, enum variants,
  and record literals, including `pub const m = @import("./x")` and
  chains two or more deep. Private members stay private through a chain.
- Nominal type identity is the canonical file path of the defining
  module, not the import literal spelling. Same-name structs from
  different files keep separate layouts; the same file reached by
  different literals, symlinks, or diamond imports is one type.
- Direct comptime arguments work: `f(@size_of(lib.P))`, and likewise
  `@align_of` and `@offset_of`, as comptime parameter arguments.
- Import ambiguity is one clear diagnostic. Resolution never prints as a
  side effect. A local file shadowing a dependency or standard library
  package name, and a dependency root with several candidate entry
  files, are also single ambiguity errors instead of silent precedence.
- Package `cfg(...)` and target sections are evaluated against the
  selected `--target`, not the host. The lockfile pins dependencies for
  all targets, with the target predicate recorded, and other-target
  dependencies are validated (path and version shape) even when they are
  not fetched for the current target.
- `pub(package)` and private struct fields are enforced everywhere a
  field can be reached: through values, construction, destructuring
  patterns, and assignment, not only through module paths.
- The formatter represents `extern "c" fn(...)` callback types,
  `pub test` and `pub bench`, and empty record literals (`E {}` and a
  typed `{}`). The line-formatter fallback is deleted; formatting is
  always the AST formatter, and invalid syntax is left untouched.
- Adversarial audit round 3 covered the areas above; findings were fixed
  and re-probed. Structured fuzz: seed 20261229 120/120 matched, seed
  777 80/80 matched. Suite: 203 expect tests, 12 cram files,
  organization check ok.

Spec example sweep: 20 fenced examples containing declarations, 3 pass
as-is, 7 use ellipsis, 2 depend on stdlib packages that do not exist
yet, 3 are fragments, and 5 are spec debt (a keyword list, a top-level
statement fragment, the old `error enum` spelling where the language
uses `enum(error)`, a signature fragment, and `[]const T`, which is
rejected by design with a plain message). These are documentation
fixes, not core bugs.

Still open / needs user acceptance before stdlib:

- `os.errno()` as the errno public surface name (current behavior kept).
- `thread.scope` detach semantics: detach inside scope does not
  unregister; scope still joins at exit (current behavior kept).
- Official hosted registry deployment (protocol and reference server
  exist; deploying is a user decision).
- Whether the spec example debt above must be cleaned up before stdlib
  resumes, or can be done alongside it.
