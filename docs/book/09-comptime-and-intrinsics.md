# Comptime and intrinsics

## Comptime const

`comptime const` is evaluated at compile time. Array lengths and other
compile-time positions accept comptime values only.

```va
comptime const N = 42

fn main(): i32 {
  const size = @size_of(i32)
  if size == 4 {
    return N
  }
  return 0
}
```

Plain `const` is a runtime immutable value. Reach for `comptime const` when
the value must exist during compilation.

## Intrinsics

Intrinsics are spelled `@name` and the list is closed. `@` is reserved for
them; attributes use `#[...]` instead. The common ones:

- `@import("path")` module namespace (chapter 7)
- `@size_of(T)`, `@align_of(T)`, `@offset_of(T, field)`
- `@int_cast(x)`, `@truncate(x)`, `@bit_cast(x)`, `@ptr_cast(x)`
- `@byte_swap(x)`, `@clz(x)`, `@ctz(x)`, `@pop_count(x)`
- `@rotate_left(x, n)`, `@rotate_right(x, n)`
- `@align_cast(x)`, `@unaligned_load(ptr)`, `@unaligned_store(ptr, value)`
- `@volatile_load(ptr)`, `@volatile_store(ptr, value)`
- `@type_info(T)` minimal size and alignment information
- `@is_error(x)` error check with narrowing (chapter 4)

An unknown intrinsic is an error that lists what is available. Unsafe
intrinsics still need an `unsafe` block.

## Type functions

A parameter of type `type` makes a function generic. There is no
`comptime` keyword on it, because a type is always known at compile
time:

```va
fn max(T: type, a: T, b: T): T {
  if a > b { return a }
  return b
}

fn main(): i32 {
  return max(i32, 40, 2)
}
```

Each set of type arguments is checked on its own, and an error names
the instantiation. A function that returns `type` builds a type:

```va
fn List(T: type): type {
  return struct { items: []T, len: usize }
}

const IntList = List(i32)

fn main(): i32 {
  const xs = IntList { items: [40, 2], len: 2 }
  return xs.items[0] + xs.items[1]
}
```

The same instantiation is the same type everywhere; `List(i32)` and
`List(str)` are different types. Methods are free functions with
`self` first, and they can be generic too:
`fn total(T: type, self: List(T)): usize`.

A function with type parameters, or with only compile-time arguments,
can also return a value. Bound with `const`, the value is computed at
compile time and used at runtime:

```va
struct Cfg { size: usize, name: str }

fn make_config(T: type): Cfg {
  return Cfg { size: @size_of(T), name: "cfg" }
}

const cfg = make_config(i64)

fn main(): i32 {
  if cfg.size == 8 {
    return 42
  }
  return 0
}
```

A compile-time value cannot contain a pointer, runtime arguments
cannot take part in compile-time evaluation, and materialized values
have a size limit. Templates are collected from the current module
only for now, so another module's generic function cannot be called
yet.
