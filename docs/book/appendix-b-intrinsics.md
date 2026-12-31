# Appendix B: Intrinsics reference

Intrinsics are compiler builtins spelled `@name`. The list is closed: `@` is
reserved for them, attributes use `#[...]` instead, and an unknown intrinsic
is a compile error. This appendix is the complete list. Every program below
compiles and runs with the current compiler; each returns exit code 42 on
success.

An invented intrinsic fails immediately:

```text
error[E0318]: unknown intrinsic `@frobnicate`; the intrinsic set is closed
  --> d.va:2:12
  |
2 |     return @frobnicate(1)
  |            ^^^^^^^^^^^^^^
```

## The closed list

Signatures use `T` and `U` for types determined by the argument or by the
expected type of the result, and every parameter is typed: `T: type` where the
argument is a type, a constraint such as `x: integer` or `p: *T` where the
checker enforces one. For the casts, `T` is the target type taken from the
expected type, the annotation or return type, and is required there.
"Unsafe" means the intrinsic requires an enclosing `unsafe { ... }` block; using it in safe code is error E0400.

| Intrinsic | Signature | Semantics | Unsafe |
| --- | --- | --- | --- |
| `@import` | `@import(path: str): module` | Load a module or package, return its namespace. Bind with `const`. | no |
| `@size_of` | `@size_of(T: type): usize` | Size of T in bytes, including padding. | no |
| `@align_of` | `@align_of(T: type): usize` | Alignment of T in bytes. | no |
| `@is_zero_valid` | `@is_zero_valid(T: type): bool` | Whether all-zero bytes are a valid T. Compile-time bool. | no |
| `@is_any_bits_valid` | `@is_any_bits_valid(T: type): bool` | Whether every bit pattern is a valid T. Compile-time bool. | no |
| `@offset_of` | `@offset_of(T: type, field: name): usize` | Byte offset of a field within T. The field name is bare, not a string. | no |
| `@type_info` | `@type_info(T: type): { size: usize, align: usize }` | Compile-time type information value with `.size` and `.align` fields. | no |
| `@type_eq` | `@type_eq(A: type, B: type): bool`, `@type_eq(value, T: type): bool` | Whether A and B are the same type, or whether the type of value is T. Compile-time bool; the type test is also written `A == B`. The value form does not evaluate value. | no |
| `@int_cast` | `@int_cast(x: numeric): T` | Checked integer conversion. Panics if the value does not fit in T. | no |
| `@truncate` | `@truncate(x: integer): T` | Keep the low bits, discard the rest. Never panics. | no |
| `@bit_cast` | `@bit_cast(x: U): T` | Reinterpret the bits of x as T. Same size required. Safe only when both types are valid for every bit pattern and have no padding; otherwise requires `unsafe`. | conditional |
| `@splat` | `@splat(vec(T, N), x: T): vec(T, N)` | Vector with every lane equal to x. | no |
| `@vec_load` | `@vec_load(vec(T, N), xs: []const T, offset: integer): vec(T, N)` | Load N lanes from a slice at offset. Bounds-checked in every mode; no alignment required. | no |
| `@vec_store` | `@vec_store(xs: []T, offset: integer, v: vec(T, N)): void` | Store the lanes of v into a slice at offset. Bounds-checked in every mode; the slice must not be read-only; no alignment required. | no |
| `@shuffle` | `@shuffle(a: vec(T, N), b: vec(T, N), mask: [M]i32): vec(T, M)` | Pick lanes from a and b by a compile-time mask; -1 is a zero lane. | no |
| `@select` | `@select(mask: vec(bool, N), a: vec(T, N), b: vec(T, N)): vec(T, N)` | Lane-wise choice by mask. | no |
| `@reduce_add` | `@reduce_add(v: vec(T, N)): T` | Sum lanes in a fixed pairwise tree. Integer nodes checked in every mode. | no |
| `@reduce_mul` | `@reduce_mul(v: vec(T, N)): T` | Multiply lanes in a fixed pairwise tree. Integer nodes checked in every mode. | no |
| `@reduce_min` | `@reduce_min(v: vec(T, N)): T` | Smallest lane. Float NaN propagates; min(-0, +0) is -0. | no |
| `@reduce_max` | `@reduce_max(v: vec(T, N)): T` | Largest lane. Float NaN propagates; max(-0, +0) is +0. | no |
| `@reduce_and` | `@reduce_and(v: vec(T, N)): T` | Bitwise AND of integer or bool lanes. | no |
| `@reduce_or` | `@reduce_or(v: vec(T, N)): T` | Bitwise OR of integer or bool lanes. | no |
| `@reduce_xor` | `@reduce_xor(v: vec(T, N)): T` | Bitwise XOR of integer or bool lanes. | no |
| `@ptr_cast` | `@ptr_cast(p: *U or integer): *T or integer` | Reinterpret a pointer as pointing to a different type. | yes |
| `@align_cast` | `@align_cast(p: *U): *T` | Assert a pointer has T's alignment. You are vouching for it. | yes |
| `@byte_swap` | `@byte_swap(x: T): T` | Reverse the byte order of an integer of at least 16 bits. | no |
| `@clz` | `@clz(x: T): T` | Count leading zero bits. | no |
| `@ctz` | `@ctz(x: T): T` | Count trailing zero bits. | no |
| `@pop_count` | `@pop_count(x: T): T` | Count set bits. | no |
| `@rotate_left` | `@rotate_left(x: T, n: integer): T` | Rotate bits left by n. | no |
| `@rotate_right` | `@rotate_right(x: T, n: integer): T` | Rotate bits right by n. | no |
| `@unaligned_load` | `@unaligned_load(p: *T): T` | Load a T from a possibly unaligned address. | yes |
| `@unaligned_store` | `@unaligned_store(p: *T, value: T): void` | Store a value at a possibly unaligned address. | yes |
| `@volatile_load` | `@volatile_load(p: *T): T` | Load that the compiler must not cache, merge, or elide. For device registers. | no, see note |
| `@volatile_store` | `@volatile_store(p: *T, value: T): void` | Store that the compiler must not cache, merge, or elide. | no, see note |
| `@is_error` | `@is_error(x: T \| E): bool` | Test whether an error union holds an error. Narrows x in the branch. | no |
| `@name_of` | `@name_of(decl: declaration): str` | Compile-time name of a declaration as a str: the last identifier as written, operand unevaluated. | no |
| `@variant_of` | `@variant_of(value: enum): str` | Variant name of an enum value (error enums and `builtin` enums included). | no |
| `@unchecked_index` | `@unchecked_index(xs: []T, i: integer): T` | Index a slice (or a `str`, giving a `u8`) with no bounds check. Out of range is on you. | yes |
| `@frozen_size` | `@frozen_size(T: type, value: *T): i64` | Size in bytes of the deep copy `sync.Frozen(T)` would make of the value at `value`, or a negative code: -1 for a cyclic graph, another negative value for out of memory. | no |
| `@frozen_copy` | `@frozen_copy(T: type, src: *T, dst: *T): void` | Deep-copy the value at `src` into the frozen storage at `dst`, relocating slices and pointers into it. The destination must hold `@frozen_size` bytes. | no |
| `@drop_value` | `@drop_value(T: type, value: T): void` | Run the cleanup of a must-consume value of type T without using it, as channel teardown does for queued elements. | yes |

Status notes, verified against the current compiler:

- `@volatile_load` and `@volatile_store` do not currently require an
  `unsafe` block for scalar types, unlike the other raw-memory
  intrinsics. A vector volatile load or store does require one; in
  safe code use `@vec_load` and `@vec_store`. Treat the scalar forms
  as unsafe anyway: a volatile access through a bad pointer is still
  a bad access. This may tighten in a future release.
- `@unchecked_index` works on slices. Indexing an array value directly
  currently fails in code generation; pass a slice (`xs[0..2]`) instead.
- `@frozen_size`, `@frozen_copy`, and `@drop_value` are the machinery
  under `sync.Frozen(T)` and channel teardown. They are accepted by the
  compiler, so they are listed here for completeness, but ordinary code
  should use the `sync` package instead of calling them directly. Their
  first argument must currently be a type parameter: writing a concrete
  type name there, as in `@frozen_size(i32, &x)`, is rejected with
  `@frozen_size takes a type and a value`, while the same call inside a
  type function with `T: type` compiles. That is a parser limitation,
  not a rule to design around.

## Layout: size, align, offset, type info

```va
struct Point {
    x: i32,
    y: i64
}

fn main(): i32 {
    const info = @type_info(Point)
    if @size_of(i32) != 4 { return 1 }
    if @align_of(i64) != 8 { return 2 }
    if @offset_of(Point, y) != 8 { return 3 }
    if info.size != 16 { return 4 }
    if info.align != 8 { return 5 }
    return 42
}
```

`Point` is 16 bytes, not 12: `y` needs 8-byte alignment, so 4 bytes of
padding sit between `x` and `y`, and the struct size rounds up to its
alignment. `@type_info(T)` currently exposes `.size` and `.align`, the same
values as `@size_of(T)` and `@align_of(T)`, as one compile-time value you
can pass around or store in a `comptime const`.

Two more type questions are compile-time bools. `@is_zero_valid(T)` asks
whether all-zero bytes are a valid `T`: true for integers, floats, `bool`,
slices, optionals, and structs built from zero-valid fields; false for
pointers, function values, and enums with no variant at discriminant 0.
`@is_any_bits_valid(T)` asks whether every bit pattern is a valid `T`:
true for integers, floats, and aggregates built only from such types;
false for `bool`, enums, pointers, slices, and optionals. Both
predicates also answer false for a struct whose fields are not
accessible where the question is asked, whatever the field types are:
a private representation cannot be forged or inspected from outside
its module, so `@is_zero_valid(fs.File)` and
`@is_any_bits_valid(fs.File)` are both false, and safe `@bit_cast`
between such a type and an integer requires `unsafe`. The `mem`
package uses the same judgments: zeroing helpers reject types that are
not zero-valid, and safe byte reinterpretation rejects types that are not
any-bit-pattern-valid. You can ask directly, including at compile time:

```va
enum Color { Red = 1, Green = 2 }

comptime const color_zero: bool = @is_zero_valid(Color)

fn main(): i32 {
    var score = 0
    if color_zero { score += 1 }
    if @is_zero_valid(i32) { score += 2 }
    if !@is_zero_valid(*i32) { score += 4 }
    if @is_any_bits_valid(u32) { score += 8 }
    if !@is_any_bits_valid(bool) { score += 16 }
    if score != 31 { return 1 }
    return 42
}
```

This program exits with code 42.

`@type_eq(A, B)` asks whether two types are the same type, as a compile-time
bool. Identity is nominal: aliases expand to their target and re-exports name
the original declaration, while distinct structs with identical fields are
different types. The same test is written `A == B`, and `A != B` is its
negation; `@type_eq` exists for the cases where full type syntax on both
sides reads better, as in `@type_eq([]const u8, T)`. An `if` or `switch`
decided by a type comparison only typechecks the taken side. With a value
first, `@type_eq(value, T)` reflects on the value: whether its type is `T`,
typechecked but not evaluated, so `@type_eq(make(), i32)` does not call
`make`. Chapter 9 teaches the full form.

```va
struct P { x: i32 }
struct Q { x: i32 }
type UserId = i32

fn main(): i32 {
    if !@type_eq(P, P) { return 1 }
    if @type_eq(P, Q) { return 2 }
    if !@type_eq(UserId, i32) { return 3 }
    if @type_eq([]u8, []const u8) { return 4 }
    return 42
}
```

## Conversions: int_cast, truncate, bit_cast

The target type comes from context, usually the binding annotation:

```va
fn main(): i32 {
    const big: i64 = 300
    const small: u8 = @int_cast(big - 258)
    const trunc: u8 = @truncate(big)
    const f: f32 = 1.0
    const bits: i32 = @bit_cast(f)
    if bits != 1065353216 { return 1 }
    if small != 42 { return 2 }
    if trunc != 44 { return 3 }
    return 42
}
```

`@int_cast` is checked: converting 300 to `u8` panics with
`integer cast out of range` and exit code 101, in every build mode where
checks are kept. `@truncate` is the deliberate opposite: 300 truncated to
`u8` is 44, the low 8 bits, no panic. Choose by intent, not by which one
compiles. `@bit_cast` reinterprets bits without converting the value: the
`f32` 1.0 becomes the `i32` with the same bit pattern. Plain `T(x)` casts
cover the conversions that cannot fail; reach for these intrinsics when the
conversion is checked, wrapping, or bitwise.

## Bit operations

```va
fn main(): i32 {
    const x: u32 = 0x12345678
    if @byte_swap(x) != 0x78563412 { return 1 }
    if @clz(1) != 31 { return 2 }
    if @ctz(8) != 3 { return 3 }
    if @pop_count(0b1011) != 3 { return 4 }
    if @rotate_left(1, 4) != 16 { return 5 }
    if @rotate_right(16, 4) != 1 { return 6 }
    return 42
}
```

These map to single hardware instructions on targets that have them. The
count intrinsics take the operand's width from its type: `@clz(1)` on a
32-bit value counts 31 leading zeros. Annotate the value when the width
matters. `@byte_swap` is the endianness conversion primitive; there is no
separate to-big-endian intrinsic because the swap is symmetric.

## Pointers: ptr_cast and align_cast

```va
fn main(): i32 {
    var x: i32 = 42
    const p: *i32 = &x
    unsafe {
        const q: *u8 = @ptr_cast(p)
        _ = q
        const r: *i32 = @align_cast(p)
        return *r
    }
}
```

Both require `unsafe`. Outside a block, the compiler stops you:

```text
error[E0400]: @ptr_cast requires an unsafe block
  --> i.va:4:20
  |
4 |     const q: *u8 = @ptr_cast(p)
  |                    ^^^^^^^^^^^^
```

`@ptr_cast` changes what a pointer points at without changing the address.
`@align_cast` keeps the type and asserts the alignment: you promise the
address satisfies `*T` alignment, and the compiler believes you. A wrong
promise is undefined behavior you asked for, which is why it is unsafe.

## Raw memory: unaligned and volatile access

```va
fn main(): i32 {
    var x: i32 = 0
    const p: *i32 = &x
    unsafe {
        @unaligned_store(p, 40)
        @volatile_store(p, @unaligned_load(p) + 2)
        return @volatile_load(p)
    }
}
```

`@unaligned_load` and `@unaligned_store` require `unsafe`; they exist for
packed wire formats and file layouts where fields are not naturally aligned.
`@volatile_load` and `@volatile_store` are for memory-mapped device
registers: each access really happens, in order, exactly as written. As
noted above, volatile access does not currently require `unsafe`, but write
it inside an `unsafe` block anyway, as here, so the intent is clear and the
code survives the rule tightening.

## Unchecked indexing

```va
fn first(xs: []const i32): i32 {
    unsafe {
        return @unchecked_index(xs, 0)
    }
}

fn main(): i32 {
    const xs = [42, 2]
    return first(xs[0..2])
}
```

The parameter is `[]const i32` because slicing the `const` array in `main`
yields a read-only view. Normal indexing is bounds-checked and panics out of range.
`@unchecked_index` skips the check for hot loops where you have already
proven the index valid. It requires `unsafe`, and an out-of-range index is
undefined behavior, not a panic. The burden of proof moved to you; leave a
comment saying why the index is in range.

## Declaration names and enum variant names

`@name_of` names a declaration. It returns the last identifier as
written, unqualified, and the operand is not evaluated, so it is safe
on a must-consume value and needs no `unsafe` block to name a mutable
global. It works for types, aliases, functions, consts, vars, locals,
parameters, fields with or without an instance, variants, methods,
module aliases, and imported members. A generic type instantiation
names the type function: `@name_of(List(i32))` is `"List"`. An alias
names itself, not its target. Calls are rejected, because a call is
not a declaration: write `@name_of(side)`, not `@name_of(side())`.

`@variant_of` names the variant of an enum value. The two are
different questions: for an enum local `color` holding `Color.Green`,
`@name_of(color)` is `"color"` and `@variant_of(color)` is `"Green"`.
Formatting an enum with `{}` prints its backing integer, the
discriminant counting from 0 in declaration order.

```va
const builtin = @import("builtin")

struct Point {
    pub x: i32,
    pub y: i32
}

enum Color { Red, Green, Blue }
enum(error) Problem { Missing, Broken }

comptime const field_name: str = @name_of(Point.x)

fn main(): i32 {
    const color = Color.Green
    if field_name != "x" { return 1 }
    if @name_of(color) != "color" { return 2 }
    if @variant_of(color) != "Green" { return 3 }
    if @variant_of(Problem.Missing) != "Missing" { return 4 }
    if @name_of(builtin.os) != "os" { return 5 }
    if @variant_of(builtin.os) == "" { return 6 }
    return 42
}
```

`@variant_of(builtin.os)` is `"linux"` on a Linux target, `"windows"`
on Windows, and so on, while `fmt.println("os={}", [builtin.os])`
prints `os=0` on Linux. The integer is the default because it is what
the value is; the name is one explicit intrinsic away. Both intrinsics
work in `comptime const` position. `@name_of` on a literal, a closure,
an anonymous type, or a bare `@import(...)` is a compile error
suggesting the declaration form, and `@variant_of` on a non-enum value
is a compile error.

## Frozen values: frozen_size, frozen_copy, drop_value

These three back `sync.Frozen(T)` (chapter 12). `@frozen_size(T, &copy)`
measures the deep copy, `@frozen_copy(T, &copy, dst)` writes it into
storage of that size, and `@drop_value(T, value)` finishes a
must-consume value that will never be received, which is how a closed
channel cleans up its queued elements. `@drop_value` requires
`unsafe`; the other two do not, but a destination smaller than
`@frozen_size` bytes is memory corruption the compiler cannot see, so
treat all three as `sync` internals. Inside a type function they look
like this:

```va
fn frozen_round_trip(T: type, value: T): T {
    var copy = value
    const size = @frozen_size(T, &copy)
    if size <= 0 { panic("frozen size") }
    var out: T
    @frozen_copy(T, &copy, &out)
    unsafe { @drop_value(T, copy) }
    return out
}

fn main(): i32 {
    return frozen_round_trip(i32, 42)
}
```

This program exits with code 42. Prefer `sync.frozen_freeze` and
`Frozen(T).read` in real code: they own the storage, check the size
codes, and hand readers a view that cannot mutate or escape.

## Errors and imports

`@import` and `@is_error` are the two intrinsics you will use daily:

```va
const fmt = @import("fmt")
const io = @import("io")

enum(error) ParseError {
    BadInput
}

fn parse(ok: bool): i32 | ParseError {
    if ok { return 42 }
    return ParseError.BadInput
}

fn main(): void | io.IoError {
    const good = parse(true)
    if @is_error(good) {
        fmt.println("unexpected error", [])?
        return
    }
    fmt.println("value {}", [good])?
    return
}
```

`@import("fmt")` loads a standard library package by its short path; there
is no `std.` prefix, and local files import by relative path
(`@import("./helper")`). `@is_error(x)` tests an error union and narrows it:
after the early return above, `good` is known to be an `i32`, so it can be
printed directly. The postfix `?` operator is the propagation shorthand for
the same idea when the caller can carry the error.
