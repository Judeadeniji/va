# 0070: Explicit return only, no implicit return

**Status: Accepted (user ruling, 2026-12-29).** Amends D-CTL-5 (the
implicit-return part), Q-SYN-2 and Q-CTL-1 (blocks as expressions), and
item 6 of decisions/0065 (return inference).

## Ruling

- A function or closure body is a statement block. Its last expression is
  not returned automatically; it is an ordinary expression statement and
  its value is discarded.
- Returning a value always takes an explicit `return expr`, as in
  TypeScript. `return` is not only for early exit.
- Value-yielding control flow keeps its implicit value. The arms of an
  `if` or `switch` expression, and a block expression used as a value,
  still produce their last expression's value, with no `return` inside
  them. `return if c { 1 } else { 2 }` returns the value of the `if`.
- Return type inference reads the explicit `return` expressions only,
  uniformly for private and public functions (decisions/0065 item 6
  stands, with this narrower input). A function with no `return`
  expressions is `void`. An explicit annotation is allowed and checked.
- `void` is the unit type and also a unit value, so `return void` works.
  Bare `return` works in a `void` function and in a `void | E` function,
  where it returns the `void` success value. Falling off the end of a
  `void` or `void | E` function also returns the `void` success value.
- `main` keeps its three signature shapes: `void`, `i32`, and
  `void | E` where `E` is `error` or a declared error enum. An `i32` main
  must return its exit code explicitly on every path. A `void | E` main
  that returns an error prints `error: main returned an error` and exits
  with code 1; bare `return` or falling off the end exits 0.

```va
fn add(a: i32, b: i32): i32 {
    return a + b
}

fn pick(c: bool): i32 {
    return if c { 1 } else { 2 }
}
```

## Rationale

One spelling for leaving a function with a value keeps every exit path
visible and grep-able, and it matches the TypeScript surface the rest of
the syntax borrows from. Implicit return also had two silent failure
modes. Adding a statement after the final expression quietly changed
what a function returned. And a fallible call written as the last
expression looked like its error was being returned or propagated, when
the value was in fact dropped. Explicit `return` removes both traps at
the cost of one keyword on the common path. Keeping implicit values in
`if`, `switch`, and block expressions preserves the expression-oriented
style where it is local and unambiguous, since those values are consumed
by the surrounding expression rather than crossing a function boundary.

## Consequences

- A function with a non-`void` annotated return type (other than
  `void | E`) that can reach the end of its body without returning is a
  compile error. The missing-return diagnostic names the function and
  says plainly that the last expression is not returned automatically,
  suggesting `return` in front of it if that was the intended value.
- An error-union value left as the last expression of a function body,
  where it would be silently discarded, is a compile error. The
  diagnostic offers the three honest spellings: propagate with `?`,
  handle with `switch`, or write `return` in front of it.
- Existing code and examples migrate mechanically: insert `return`
  before the last expression of any function or closure body that relied
  on implicit return. Arms of `if`, `switch`, and block expressions do
  not change.
- `defer` and `errdefer` rules are unchanged: neither may contain
  `return`, and the return expression is still evaluated before deferred
  cleanup runs.
- Diagnostics stay plain and actionable and never cite this record or
  any other internal decision ID.
