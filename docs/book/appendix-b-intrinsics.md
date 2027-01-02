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
| `@const_cast` | `@const_cast(x: []const T): []T` | Remove constness from the type of x, including read-only slices nested in optionals, arrays, tuples, and records. Safe when the type has no read-only slice in it, because the value is copied; stripping a `[]const T` requires `unsafe`. | conditional |
| `@byte_swap` | `@byte_swap(x: T): T` | Reverse the byte order of an integer of at least 16 bits. | no |
| `@clz` | `@clz(x: T): T` | Count leading zero bits. | no |
| `@ctz` | `@ctz(x: T): T` | Count trailing zero bits. | no |
| `@pop_count` | `@pop_count(x: T): T` | Count set bits. | no |
| `@rotate_left` | `@rotate_left(x: T, n: integer): T` | Rotate bits left by n. | no |
| `@rotate_right` | `@rotate_right(x: T, n: integer): T` | Rotate bits right by n. | no |
| `@sqrt` | `@sqrt(x: T): T` | Correctly rounded square root. T is `f32` or `f64`. Availability depends on the target, see below. | no |
| `@fabs` | `@fabs(x: T): T` | Clear the sign bit, change nothing else. A NaN keeps its payload exactly. | no |
| `@ceil` | `@ceil(x: T): T` | Round toward positive infinity to an integral value. | no |
| `@floor` | `@floor(x: T): T` | Round toward negative infinity to an integral value. | no |
| `@trunc` | `@trunc(x: T): T` | Round toward zero to an integral value. | no |
| `@rint` | `@rint(x: T): T` | Round to nearest, ties to even. Always ties to even, never a dynamic mode. | no |
| `@fma` | `@fma(a: T, b: T, c: T): T` | Fused multiply-add: exact `a * b + c`, rounded once. The only fusion in VA. | no |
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
| `@drop_value` | `@drop_value(T: type, value: T): void` | Finish a must-consume value of type T through its receiver-only finisher, recursively, as container and channel teardown does for remaining elements. A file is closed and a child is killed and reaped. | yes |
| `@zero_if_must_consume` | `@zero_if_must_consume(T: type, slot: *T): void` | Zero the slot when T is must-consume, so a vacated container slot cannot resurrect a stale element; plain element slots are left alone. Container teardown machinery. | yes |

Status notes, verified against the current compiler:

- `@volatile_load` and `@volatile_store` do not currently require an
  `unsafe` block for scalar types, unlike the other raw-memory
  intrinsics. A vector volatile load or store does require one; in
  safe code use `@vec_load` and `@vec_store`. Treat the scalar forms
  as unsafe anyway: a volatile access through a bad pointer is still
  a bad access. This may tighten in a future release.
- `@unchecked_index` works on slices. Indexing an array value directly
  currently fails in code generation; pass a slice (`xs[0..2]`) instead.
- `@frozen_size`, `@frozen_copy`, `@drop_value`, and
  `@zero_if_must_consume` are the machinery under `sync.Frozen(T)`
  and container and channel teardown. They are accepted by the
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

## Float hardware operations

`@sqrt`, `@fabs`, `@ceil`, `@floor`, `@trunc`, `@rint`, and `@fma`
are the scalar float operations that hardware does in one
instruction. Each takes `f32` or `f64` arguments, all of the same
type, and returns that type. They are safe, they never panic, and
they report everything through the returned value: no errno, no
exception flags. The `math` package functions of the same names are
the portable versions; these intrinsics are the hardware spelling,
for code that wants the instruction and accepts the availability
rules below.

```va
const builtin = @import("builtin")

fn main(): i32 {
    if @sqrt(16.0) != 4.0 { return 1 }
    if @fabs(-2.5) != 2.5 { return 2 }
    const x: f32 = 9.0
    if @sqrt(x) != 3.0 { return 3 }
    if builtin.cpu_has_fp_round {
        if @ceil(-1.5) != -1.0 { return 4 }
        if @floor(-1.5) != -2.0 { return 5 }
        if @trunc(-1.5) != -1.0 { return 6 }
        if @rint(2.5) != 2.0 { return 7 }
        if @rint(3.5) != 4.0 { return 8 }
    }
    return 42
}
```

This program exits with code 42 on every target in the table
below. `@sqrt` and `@fabs` are used directly, and the rounding
intrinsics sit behind the `builtin.cpu_has_fp_round` feature fact,
because the default x86_64 build does not guarantee a rounding
instruction: there they need `--cpu x86-64-v2` or higher, as
explained under availability below. `@fma` is not in the program
for the same reason; it needs `--cpu x86-64-v3` or higher on
x86_64, and is always available on aarch64.

What each operation means, exactly:

- `@sqrt(x)` is the correctly rounded square root: the exact root
  rounded to nearest, ties to even. `@sqrt(-0.0)` is `-0.0`,
  `@sqrt` of positive infinity is positive infinity, and `@sqrt`
  of a negative value or negative infinity is NaN.
- `@fabs(x)` clears the sign bit and changes no other bit. It is
  a bit operation, not arithmetic: `@fabs(-0.0)` is `0.0`, and a
  NaN, signaling or quiet, keeps its payload bit for bit with the
  sign cleared.
- `@ceil`, `@floor`, and `@trunc` round to an integral value
  toward positive infinity, negative infinity, and zero.
  `@rint` rounds to the nearest integral value, ties to the even
  one: `@rint(2.5)` is `2.0` and `@rint(3.5)` is `4.0`. It always
  does this. Unlike C `rint`, it does not read a dynamic rounding
  mode, because VA has none. All four preserve the sign of a zero
  result (`@ceil(-0.5)` is `-0.0`, `@floor(0.5)` is `0.0`), return
  infinities and already-integral values unchanged, and return
  NaN for NaN.
- `@fma(a, b, c)` computes the exact value of `a * b + c` and
  rounds it once, to nearest, ties to even. That single rounding
  is the point: `a * b + c` written out rounds the product first
  and can differ in the last bit, and the compiler never fuses
  the written-out form for you. `@fma` is the only fusion in VA.
  Invalid cases are NaN: a zero times an infinity, or a product
  infinity plus an opposite-sign infinity. Overflow is infinity
  and underflow is gradual, through the subnormals, with the one
  rounding applied to the exact result.

For every operation except `@fabs`, a NaN result's payload and
sign are unspecified: hardware produces its own quiet NaN, and VA
does not post-check it into a canonical one. The generic `math`
implementations construct their NaN results explicitly and can
differ in payload. Everything else is bit-identical between the
intrinsic and the correctly rounded result, subnormals included:
gradual underflow is required, and VA never enables flush-to-zero
or denormals-are-zero. Foreign code that changes the hardware
rounding mode or enables flushing through FFI is outside the
contract; `@sqrt` and `@fma` instructions would follow the
hardware mode, while the four rounding intrinsics always round in
their named direction.

These operations also work at compile time, with the same
meaning: a `comptime const` computed with `@sqrt` or `@fma` holds
exactly the bits the runtime instruction would produce for the
same operand values, including signed zero, infinity, NaN, and
subnormal results. Compile-time evaluation computes the operation
exactly; it does not call the build machine's math library, so
the answer does not depend on where you compile.

```va
comptime const root: f64 = @sqrt(2.0)
comptime const magnitude: f64 = @fabs(-2.5)

fn main(): i32 {
    if root != @sqrt(2.0) { return 1 }
    if magnitude != 2.5 { return 2 }
    return 42
}
```

This program exits with code 42. The same holds for the other
five where they are available: a `comptime const` holding
`@fma(1.5, 2.0, 0.25)` is exactly `3.25`, computed at compile
time, on a target with a fused multiply-add.

### Availability: feature facts, not libcalls

An intrinsic is available only where the declared target
guarantees an instruction for it. Where it does not, using it is
a compile error that names the fix. The compiler never lowers
one of these to a math library call instead: VA does not link a
math library, and a hidden call would be a portability cliff.

| Target | `@sqrt` | `@fabs` | `@ceil` `@floor` `@trunc` `@rint` | `@fma` |
| --- | --- | --- | --- | --- |
| x86_64, default | yes | yes | no, needs `--cpu x86-64-v2` or higher | no, needs `--cpu x86-64-v3` or higher |
| aarch64 | yes | yes | yes | yes |
| wasm32 | yes | yes | yes | no, base wasm has no scalar fused multiply-add |
| arm | yes | yes | no | no |
| x86 (32-bit), riscv64 | no | yes | no | no |

The default x86_64 build requires only the portable baseline
CPU. Asking for `--cpu x86-64-v3` to get `@fma` makes the binary
require a v3 CPU, the same trade as every `--cpu` opt-in; there
is no runtime detection that picks the instruction when present
and a fallback when absent. On wasm32 the mapping is the base
instruction set exactly: `f64.sqrt`, `f64.abs`, `f64.ceil`,
`f64.floor`, `f64.trunc`, `f64.nearest`, and the `f32` forms. On
32-bit x86, `@sqrt` would be the x87 instruction with excess
precision, and on riscv64 VA's baseline does not enable the
floating-point extensions, so both would need a library call and
are errors instead. `@fabs` is a bit operation everywhere, so it
is always available.

Portable code branches on the feature facts
`builtin.cpu_has_fma` and `builtin.cpu_has_fp_round`, two booleans
that say what the declared target guarantees, separate from
`builtin.arch`. A branch on a target fact is pruned before
typechecking, so each target checks only the branch it takes:

```va
const builtin = @import("builtin")
const math = @import("math")

fn fused(a: f64, b: f64, c: f64): f64 {
    if builtin.cpu_has_fma {
        return @fma(a, b, c)
    } else {
        return math.fma(a, b, c)
    }
}

fn main(): i32 {
    if fused(1.5, 2.0, 0.25) != 3.25 { return 1 }
    return 42
}
```

This program exits with code 42 on every target: on aarch64 and
on x86_64 built with `--cpu x86-64-v3` it takes the intrinsic, and
elsewhere the generic `math.fma`, with the same correctly rounded
result either way. Note what the fact does not do: `--cpu native`
and specific CPU model names do not set it, because the exact
host feature set is not a target fact. Name the level you require,
`--cpu x86-64-v3`, and the fact follows.

Wrong types are ordinary intrinsic errors. The arguments must be
scalar `f32` or `f64`, all the same type for `@fma`; integers and
vectors are rejected:

```text
error[E0318]: @sqrt takes one f32 or f64 argument, got i32
```

Convert explicitly, `f64(x)`, when the value starts life as an
integer. Vector lanes do not take these intrinsics yet; apply
them per lane or use the `math` functions.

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

## Const: const_cast

```va
fn main(): i32 {
    const x = 40
    var y = @const_cast(x)
    y = y + 2
    var buf: [2]i32 = [40, 2]
    const view: []const i32 = buf[0..2]
    var writable: []i32 = unsafe { @const_cast(view) }
    writable[0] = y - 2
    buf[1] = 2
    return buf[0] + buf[1]
}
```

`@const_cast` removes constness from a value's type and emits no code:
`[]const T` becomes `[]T`, including read-only slices nested inside an
optional, array, tuple, or record, and the result type is derived from
the argument, so no annotation is needed to say what it gives. The
safety rule follows the data. A value whose type contains no read-only
slice, like the `i32` above, is copied, and writing to the copy cannot
touch the original, so that cast is safe. A slice is a pointer plus a
length, so stripping `[]const T` hands out a writable view of storage
that was promised read-only: that cast requires `unsafe`, and you are
asserting the underlying storage really is writable. In safe code the
compiler stops you and says so:

```text
error[E0400]: @const_cast of []const i32 requires an unsafe block: the result, []i32, can write through storage that was read-only. Wrap it in `unsafe { ... }` only when you know the underlying storage really is writable
```

The cast never converts between types, and it cannot strip constness
from inside a named struct type or a function type, whose fields and
signature are their identity; cast the read-only field or value
itself. It does not convert `str` to bytes either: use
`mem.bytes_from_str(s)` for the `[]const u8` view, then cast that
inside `unsafe` if the bytes really are writable. Provenance is
preserved, so a frame slice cast to writable still cannot escape its
function.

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
must-consume value through its receiver-only finisher, recursively,
which is how container teardown finishes remaining elements and a
closed channel cleans up its queued elements.
`@zero_if_must_consume(T, slot)` clears a vacated element slot so a
stale copy cannot be finished twice. Both require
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
