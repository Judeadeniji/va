# Bindings and values

## Declaring values

There are exactly three declaration forms:

```va
fn main(): i32 {
  const x = 40
  var y = 2
  y = y + x
  return y
}
```

- `const` declares a value that never changes.
- `var` declares a mutable value.
- `comptime const` declares a value computed at compile time (chapter 9).

Bare assignment is reassignment only. `x = 2` never declares `x`; if `x` was
not declared with `var`, it is an error, and the diagnostic tells you which
form to write. There is no `let`.

Types can be written explicitly after a colon:

```va
fn main(): i32 {
  const a: i32 = 0x2A
  const b: f64 = 1.5
  const c: bool = true
  const s: str = "va"
  if c && b > 1.0 {
    _ = s
    return a
  }
  return 0
}
```

## Discarding a value

`_ = expr` evaluates and discards. That is the explicit discard form.
`const _ = expr` is rejected. A plain call as a statement also discards its
result, except error unions in last position and must-consume values such as
thread handles, which must be handled.

## Statements

Statements end at newlines. There are no semicolons; writing one is an error
with a plain message. A line continues when it is syntactically incomplete,
for example after a binary operator or inside unclosed brackets.

Comments are `//` line comments and nested `/* ... */` block comments.
`///` is a doc comment.

## Types and literals

Integers: `i8 i16 i32 i64 i128`, unsigned `u8` to `u128`, plus `isize` and
`usize`. Floats: `f16 f32 f64`. Also `bool`, `str`, `void`, arrays `[N]T`,
slices `[]T`, tuples `[T, U]`, optionals `?T`, pointers `*T` and `[*]T`.

Literals include decimal, hex `0x2A`, octal, binary, with `_` separators,
floats, strings, raw strings, and `true` / `false` / `null`.

VA does not convert between numeric types automatically. An `i32` is not an
`i64`, and an integer is not a float. Convert explicitly.

## Arrays, slices, tuples

```va
fn main(): i32 {
  const xs: [3]i32 = [40, 1, 1]
  var total = 0
  for x in xs {
    total = total + x
  }
  return total
}
```

A slice `[]i32` is a view over elements with a length. `str` is a slice of
bytes with text meaning. Tuples destructure:

```va
fn main(): i32 {
  const pair: [i32, i32] = [40, 2]
  const [a, b] = pair
  return a + b
}
```

Destructuring declarations need `const` or `var`, and `_` elements discard
that part: `const [a, _] = pair` (fragment).
