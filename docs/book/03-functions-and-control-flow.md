# Functions and control flow

## Functions

```va
fn add(a: i32, b: i32): i32 {
  return a + b
}

fn main(): i32 {
  return add(40, 2)
}
```

Return types follow a colon. Returns are explicit: the last expression of a
function body is never returned implicitly. A function with no `return` of a
value returns `void`. Every path through a value-returning function must
return, or the compiler says which path is missing.

The return type may be omitted and inferred from the explicit returns, for
private and public functions alike. Writing it is clearer and recommended
for public APIs.

## If, switch, loops

`if` and `switch` are expressions when every arm produces a value:

```va
fn main(): i32 {
  var total = 0
  for i in 0..5 {
    total = total + i
  }
  const label = if total == 10 { 42 } else { 0 }
  var n = 0
  while n < 3 {
    n = n + 1
  }
  return label
}
```

Inside an `if` or `switch` expression, the arm's last expression is its
value. That implicit value belongs to control flow, not to functions, so
`return if c { 1 } else { 2 }` needs no `return` inside the arms (fragment).

`switch` matches values, ranges, and enum variants, and must be exhaustive:

```va
enum Color { Red, Green, Blue }

fn code(c: Color): i32 {
  return switch c {
    case Color.Red { 1 }
    case Color.Green { 42 }
    case Color.Blue { 3 }
  }
}

fn main(): i32 {
  return code(Color.Green)
}
```

Loops are `for x in iterable`, `for i in 0..n` (exclusive) or `0..=n`
(inclusive), and `while cond`. `break` and `continue` work as expected.
There is no fallthrough in `switch`.

## Defer and errdefer

`defer` runs at scope exit, on every path. `errdefer` runs only when the
function returns an error.

```va
fn main(): i32 {
  var x = 40
  defer {
    x = x + 2
  }
  return x
}
```

That program returns 40: the return value is taken before the deferred block
runs. Use `defer` for cleanup such as closing a handle, not for changing a
result. `return` inside `defer` or `errdefer` is an error.

## Union narrowing

A general union such as `i32 | str` narrows by member type in
`switch`, and with the `is` test in `if` and `while`:

```va
fn describe(x: i32 | str): i32 {
  switch x {
    case i32 { return x }
    case str => |s| { return 7 }
  }
}

fn main(): i32 {
  return describe(42)
}
```

Inside an arm the scrutinee has the member type, and the arrow form
binds the payload under a new name. Named and applied member types
take the arrow form, for example `case Point => |p|`, so they cannot
be confused with a record pattern. A switch must cover every member
or add an `else` arm. In `if x is i32`, the then branch sees `x` as
`i32` and the else branch sees the remaining members. Assigning to a
narrowed name ends the narrowing.
