# 0069 — Binding forms: bare assignment is reassignment only

**Status: Accepted (user ruling, 2026-12-29).** Supersedes the bare-binding
part of D-VAL-1.

## Ruling

- A bare `x = 2` is only reassignment of an existing mutable binding. It
  never declares a name.
- A value that never changes is declared with `const x = 2` (runtime
  immutable) or `comptime const x = 2` (compile-time constant).
- A mutable value is declared with `var x = 2`.
- Typed forms keep the annotation after the name: `const x: i32 = 2`,
  `var x: i32 = 2`.
- Destructuring declarations carry the keyword too: `const [a, b] = pair`,
  `var Point { x, y } = p`. A bare pattern (`[a, b] = pair`) only reassigns
  existing `var` names.
- Parameters, `for` patterns, switch payload bindings, and local function
  declarations bind by position, take no keyword, and are immutable.
- Shadowing in an inner scope uses a fresh `const`/`var` declaration;
  same-scope redeclaration stays an error.

## Diagnostics

Assigning to an undeclared name explains both spellings (`const` for a
value that never changes, `var` if it changes). Assigning to a `const` or
`comptime const` names the declaration kind and suggests `var`. Messages
are plain and actionable and never cite internal decision records.

## Also in this slice

Properly colored output (diagnostics, CLI summaries, test/bench results,
help) honoring `--color`, `NO_COLOR`, `CLICOLOR_FORCE`, `TERM=dumb`, and
whether the destination is a terminal; JSON stays plain. CLI user
experience: `va` with no arguments prints help, `va help`, `va -h`, and
`va --help` work, per-command help with examples, did-you-mean for unknown
commands and flags, consistent exit codes, shell completions, and
progress/timing output for builds.
