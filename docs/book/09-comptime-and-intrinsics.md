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
