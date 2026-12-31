# 0097: Reachability decides analysis, not only emission

Status: accepted 2026-12-31 (user ruling: Option B). Implemented in
the driver demand planner (`driver_reach.ml`).

## Decision

Analysis is demand-driven. Roots depend on the command:

- `va build`, `va run`, `va dump`: `main`, exported `extern`
  definitions, own-package global initializers, and (with no
  `main`) public exports. Unreached code, including broken unreached
  code in the own package, does not block the build.
- `va check`, `va test`, `va bench`: every declaration in the root
  package, plus dependencies as reached. Own errors are never
  hidden from check.
- Dependencies, stdlib included, are always lazy. Importing a
  package costs a manifest lookup until a member is used; an unused
  import of a missing file still errors.
- `--check-deps` roots at every declaration in every package, for
  CI that wants eager dependency checking.

Demand propagates by name, deliberately over-approximate: a
declaration is analyzed when its name or `Owner.name` occurs in
kept code, plus implicit names (cleanup, vtable constructors).
Type declarations stay for layout. Templates instantiate on use, as
before. A module loaded again under a wider demand reloads with
the union; merged MIR prefers real bodies, and import snapshots
refresh from the cache, so identity is unchanged.

## Consequences, chosen

- Build and check can disagree on broken unused own code. The book
  teaches this; check is the gate.
- Dependency errors and warnings in unreached code are hidden
  until used. The dependency's own check catches them.
- Dependency global initializers and top-level `comptime` blocks
  run only when reached. Own globals always run.
- Reached code keeps identical diagnostics, MIR, and symbols;
  backend pruning stays as a backstop.

## Limits, stated plainly

- Demand is syntactic and name-based, not a typed query graph.
  It over-approximates (same-named declarations are kept together)
  and relies on the edge catalogue being covered by tests:
  methods, associated constructors, templates, vtables, closures,
  spawn targets, comptime calls, re-exports.
- The LSP still analyzes eagerly; migrating it onto demand is a
  later slice. Editor diagnostics may therefore report dependency
  errors that `va check` does not.
- No cross-process frontend cache yet. The demand sets are the
  shape such a cache would key on.
