# 04 — Control flow

**Status:** Working draft. Nothing here is ratified.

## Scope

Conditionals, multi-way dispatch, loops, loop control, `return`, and `defer`.
Error propagation (`?`) and the `@is_error(x)` check are in
[06 Errors](06-errors.md) even though they are control flow, because their
design is inseparable from the error model.

## Conditionals

### D-CTL-1 — `if` / `else`

**Status: Accepted (2026-12-19).** `if` is an expression, not just a statement. Blocks are expressions per Q-SYN-2, with one exception: a function or closure body is a statement block, and its last expression is not returned (D-CTL-5, amended 2026-12-29).

```
if condition { ... }
if condition { ... } else { ... }
if condition { ... } else if other { ... } else { ... }
```

The condition must be `bool`. There is no truthiness: `if 1` is a type error.
Braces are always required, including for one-statement bodies.

**Why.** Truthiness is a source of typos (`if (ptr)` for `if (ptr != null)`)
and of inconsistency between types. Mandatory braces prevent the
`goto fail`-class of bug and make the formatter's job mechanical.

Every branch of an `if` used as an expression must produce a value of the same type.

### D-CTL-2 — `switch`

**Status: Accepted (2026-12-19), amended 2026-12-20.** One construct for
multi-way dispatch, with patterns.

**Syntax — case arm forms:**

```
switch value {
    case 0 { ... }                          // literal, no arrow
    case 0 => { ... }                       // literal, arrow optional
    case 1..=9 { ... }                      // range, inclusive
    case Color.Red { ... }                  // tag-only enum variant
    case Color.Red => { ... }               // same, arrow optional
    case Shape.Circle => |r| { ... }        // single payload binding (arrow required)
    case Shape.Rect => |w, h| { ... }       // multiple payloads, comma-separated
    case n if n > 0 => { ... }              // guard clause, no payload
    case n if n > 0 { ... }                 // guard clause, arrow optional
    case _ => { ... }                       // wildcard catch-all
    case _ { ... }                          // wildcard catch-all, arrow optional
    else => { ... }                         // required for non-exhaustive enums
    else { ... }                            // same, arrow optional
}
```

**Payload binding rules:**

- The arrow `=>` is **required** when a payload is bound (`|r|`, `|r, g, ...|`).
- The arrow is **optional** when no payload is bound.
- Commas separate multiple payload variables: `|w, h|`.
- A single payload uses `|r|` (no comma needed).

**Rules:**

- No fallthrough. Each arm is independent.
- Exhaustiveness is checked for enums and booleans; `else` is required
  otherwise.
- Duplicate or unreachable arms are errors.
- `switch` is an expression when every arm produces a value.

**Why.** Fallthrough is the most common `switch` bug in C. Exhaustiveness is
the main reason to have sum types at all. One construct means users do not have
to choose between `switch` and `match`.

**Alternatives.** Separate `match` for patterns and `switch` for values (Rust +
C). Rejected: two constructs with overlapping semantics is a permanent
documentation cost.

**Open sub-questions.** Guard clauses (`case n if n > 0 { ... }`)? Proposal:
yes, evaluated in order.

## Loops

### D-CTL-3 — Two loop forms

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Two loop forms:

```
for i in 0..n { ... }          // range, exclusive end
for x in collection { ... }    // iterator
while condition { ... }        // pre-test loop
```

`loop` is not a keyword (D-SYN-5). An unbounded loop is written
`while true { ... }`. There is no C-style three-clause `for`. `for` always
iterates a range or an iterator.

**Why.** The three-clause form is a place where off-by-one errors live, and its
update clause is a statement in an expression position. Ranges and iterators
cover the real uses. `while true` already says what an infinite loop is without
a second keyword.

**Alternatives.** Keep the three-clause form for performance-minded users.
Rejected: `while` plus explicit increment is equivalent and clearer. A separate
`loop` keyword was removed by D-SYN-5.

**Open sub-questions.** Is `for` desugared to `while` in the IR, and does that
matter for debug info? (Proposal: yes, with source mapping preserved.)

```
for i in 0..n { ... }          // range, exclusive end
for x in collection { ... }    // iterator
while condition { ... }        // pre-test loop
```

`loop` is not a keyword (D-SYN-5). An unbounded loop is written
`while true { ... }`. There is no C-style three-clause `for`. `for` always
iterates a range or an iterator.

**Why.** The three-clause form is a place where off-by-one errors live, and its
update clause is a statement in an expression position. Ranges and iterators
cover the real uses. `while true` already says what an infinite loop is without
a second keyword.

**Alternatives.** Keep the three-clause form for performance-minded users.
Rejected: `while` plus explicit increment is equivalent and clearer. A separate
`loop` keyword was removed by D-SYN-5.

**Open sub-questions.** Is `for` desugared to `while` in the IR, and does that
matter for debug info? (Proposal: yes, with source mapping preserved.)

### D-CTL-4 — `break` and `continue`

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Both take an optional label: `break :outer`, `continue :outer`.
`break` inside a `while` may carry a value: `break result`. Labels are written
with a leading colon at both the loop and the use site. A `while true` loop with
`break value` replaces the removed `loop` form.

**Why.** Labeled breaks remove the need for flag variables in nested loops,
which is one of the most common readability complaints in C-family code.

**Open sub-questions.** Are labels allowed on `for` as well as `while`?
(Proposal: yes.)

### D-CTL-5 — `return`

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20;
amended by user ruling 2026-12-29, see
[decisions/0070](decisions/0070-explicit-return.md)).** Returning a value
from a function or closure always takes an explicit `return`, as in
TypeScript. The last expression of a function body is not returned
automatically: it is an ordinary expression statement, and its value is
discarded. This is the one exception to blocks being expressions
(Q-SYN-2). Value-yielding control flow keeps its implicit value: the arms
of an `if` or `switch` expression, and a block expression used as a value,
still produce their last expression's value with no `return` inside them.
Writing `return if c { 1 } else { 2 }` returns the `if` expression's value.

```
fn add(a: i32, b: i32): i32 {
    return a + b
}
```

Rules:

- `return expr` returns `expr`. Every path through a function whose
  annotated return type is not `void` (and not `void | E`, see below) must
  end in `return expr`, `panic`, `unreachable`, or an endless loop. A path
  that can fall off the end is a compile error (missing return), and the
  diagnostic says the last expression is not returned automatically.
- Bare `return` exits a `void` function early. Falling off the end of a
  `void` function is also fine.
- `void` is the unit type and also a unit value, so `return void` is
  allowed wherever a `void` success value is expected.
- In a `void | E` function (an error union whose success type is `void`),
  bare `return`, `return void`, and falling off the end all return the
  `void` success value. Only `return some_error` (or `?` propagation)
  returns an error.
- The return type annotation may be omitted. The compiler then infers the
  return type from the function's explicit `return` expressions only,
  uniformly for private and public functions. A function with no `return`
  expressions is `void`. Explicit annotations are recommended style (the
  linter suggests them) and are checked against every `return`.
- An error-union value left as the last expression of a function body,
  where it would be silently discarded instead of returned, is a compile
  error. Propagate it with `?`, handle it with `switch`, or write `return`
  in front of it.
- `return` inside `defer` or `errdefer` is an error.

**Why.** One spelling for leaving a function with a value keeps exit paths
visible and grep-able, and matches the TypeScript surface the rest of the
syntax borrows from. It also removes a silent failure mode: under implicit
return, adding a statement after the final expression quietly changed what
a function returned, and a fallible call written as the last expression
looked propagated when its error was in fact dropped. Forbidding `return`
in `defer` prevents a genuinely confusing control-flow jump during
cleanup. Inferring return types from explicit returns keeps signatures
concise while explicit annotations remain the recommended style.

## Defer

### D-CTL-6 — `defer` and `errdefer`

**Status: Accepted (2026-12-19); `errdefer` added by the same decision.**

```
const file = fs.open(path)?
defer file.close()

const buf = alloc.allocate(size)?
errdefer alloc.free(buf)
```

Semantics of `defer`:

- Deferred statements run on normal block exit, in reverse order of
  registration (LIFO).
- They run on `return`, on `break`/`continue`, and on error propagation via
  `?`.
- They run during panic unwinding within the task, in LIFO order, stopping at
  the enclosing task boundary (D-ERR-13).
- A `defer` may not contain `return`, `break`, or `continue`.
- Deferring inside a loop body runs once per iteration, at the end of that
  iteration's block.
- Capture: a variable only read in the deferred body is copied at
  registration, so loop variables keep their per-iteration value and later
  shadowing cannot hijack the defer. A variable assigned in the body, or
  written through there (assignment to a field or index rooted at it, its
  address taken, or a method call whose receiver is taken by pointer, as
  in `xs.deinit()` where `deinit` takes `*List`), resolves at exit against
  the binding itself, so writes persist and a deferred cleanup finishes
  the binding's current state, including growth after registration. The
  same capture rule applies to `errdefer`. A plain read of a slice
  variable snapshots its header at registration.

Semantics of `errdefer`:

- An `errdefer` runs only when the enclosing block exits through an error:
  postfix `?` propagation, or a returned error value (D-ERR-7).
- It does not run on normal exit. The success path keeps the value; the
  failure path runs the cleanup, which is exactly the allocate-then-may-fail
  ownership pattern without a flag variable.
- `defer` and `errdefer` share one LIFO stack within a block. On an error
  exit, both run, in reverse registration order; on normal exit, only
  `defer`s run.
- An `errdefer` may not contain `return`, `break`, or `continue`.
- Like `defer`, an `errdefer` in a loop body is registered once per
  iteration and runs at the end of that iteration if the iteration failed.

**Why.** LIFO matches stack discipline and the intuition of "undo in reverse".
Running on every exit path is the whole point: it makes cleanup impossible to
forget. `errdefer` covers the one case `defer` cannot express cleanly: release
a resource on failure while transferring ownership on success. Without it,
that pattern needs a mutable `failed` flag or a nested block, both noisier and
easier to get wrong than one keyword that says what it does.

**Alternatives.** RAII destructors (C++), `with` blocks (Python), `using`
(C#). Deferred: destructors may be added later for user types, but
`defer`/`errdefer` remain the primitives. A conditional `defer if (err)`:
rejected; `errdefer` names the two real cases (always, on-error) without a
condition expression to evaluate at exit.

**Open sub-questions.** None. Capture was ruled on 2026-12-28 (decision
0065, item 8): read-only variables snapshot at registration, assigned
variables resolve at exit. Writing through a variable in the deferred
body, including a pointer-receiver method call, counts as assigned.
**Amended 2026-12-20 to match D-CTL-8.**
**Amended 2026-12-21: see D-ERR-13.**

### D-CTL-7 — Unreachable code

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20; amended 2026-12-21 by D-CTL-9).** Code after a `return`, `break`, `continue`, `panic`, or a
`switch` arm that returns in every branch is flagged as unreachable. It is a
warning in debug builds and an error when flow analysis proves it unreachable.

**Amended 2026-12-21: see D-CTL-9.**

**Why.** Unreachable code is nearly always a leftover or a mistake, and a
warning that fires reliably trains people to trust the compiler.

## Open questions

- **Q-CTL-1** (Closed 2026-12-19 by D-CTL-1 / Q-SYN-2; amended 2026-12-29) Is `if` an expression? Yes: `if`, `switch`, and block expressions produce values from their arms. A function or closure body is the exception: it is a statement block and returns only through explicit `return` (D-CTL-5).
- **Q-CTL-2** (Closed 2026-12-20 by user verdict) Is there a `goto`, or labeled blocks as a substitute? **No `goto`; labeled blocks for early exit from nested scopes.**
- **Q-CTL-3** (Closed 2026-12-20 by user verdict) Does `switch` support string values? **Yes** — compiled to length-then-bytes comparison.
- **Q-CTL-4** (Closed 2026-12-19 by Q-TYP-2; amended 2026-12-20) Is there a `noreturn`/`unreachable` marker? Yes — `never` is the never type. Functions that never return are declared `: never`; `never` is also the type of `return`, `panic`, and `unreachable` in expression position. `unreachable` is a statement that resolves to `never`; it marks code that cannot be executed and is not undefined behavior if reached. **D-CTL-8** (2026-12-20) specifies the build-mode-protected checked trap for `unreachable`; its panic clause is superseded by D-ERR-13, so reaching `unreachable` is an ordinary panic that unwinds to the task boundary with `defer` running. Amended 2026-12-21: see D-ERR-13.
- **Q-CTL-5** (Closed 2026-12-19 by D-CTL-6) Can `defer` be conditional? No.
  `defer` always runs on block exit; `errdefer` covers the error-only case.

## Cross-references

- `?` error propagation and `@is_error(x)` narrowing are in
  [06 Errors](06-errors.md).
- `defer` and destructors interact with [07 Memory](07-memory.md).
- Panic behavior during `defer` is in [17 Runtime](17-runtime.md).
- HIR/MIR flow analysis (must-consume, unreachable-code, definite
  initialization): [D-CTL-9](decisions/0063-D-CTL-9-flow-analysis.md).
