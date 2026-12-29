# Errors and optionals

## Errors are values

There are no exceptions and no `try`/`catch`. A function that can fail
returns an error union, written `T | E`:

```va
enum(error) ParseError { Empty, TooBig }

fn parse(n: i32): i32 | ParseError {
  if n < 0 {
    return ParseError.Empty
  }
  return n
}

fn main(): i32 {
  const v = parse(42)
  if @is_error(v) {
    return 1
  }
  return v
}
```

An error set is an `enum(error)`. Its variants are the error tags, and the
set is closed: matching must cover every tag. An ordinary enum is not an
error set.

## Propagating with `?`

Postfix `?` means: if this is an error, return it from my function now;
otherwise give me the value.

```va
const fmt = @import("fmt")

fn main(): void | io.IoError {
  fmt.println("hello {}", [42])?
  return
}
```

`?` only works when your function's error type can carry the callee's error.
Discarding an error union silently is a compile error in last position;
handle it, propagate it, or discard it explicitly with `_ =` when you truly
mean to ignore it.

`errdefer` runs cleanup only on the error path:

```va
enum(error) E { Bad }

fn f(ok: bool): i32 | E {
  var x = 40
  errdefer {
    x = 0
  }
  if !ok {
    return E.Bad
  }
  return x + 2
}

fn main(): i32 {
  const v = f(true)
  if @is_error(v) {
    return 1
  }
  return v
}
```

A panic is not an error value. `errdefer` does not run on panic; `defer`
does. Panics exit with code 101.

## Main and errors

`main` may return `void`, an integer, or `void | SomeError`. Bare `return`
and `return void` are both the success path in a `void | E` main. Returning
an error prints a label and exits nonzero.

## Optionals

`?T` is a `T` or absent. Absence is `null`. Pointers are never null; use
`?*T` when a pointer may be absent.

```va
fn find(n: i32): ?i32 {
  if n > 0 {
    return n
  }
  return null
}

fn main(): i32 {
  const v = find(42)
  return v || 0
}
```

`v || fallback` gives the value or the fallback. `v.?` asserts presence and
panics if absent (fragment). Prefer the fallback or an explicit check; use
`.?` only when absence is a bug.
