# Types

VA is statically typed: every value has a type, known at compile time, and the compiler checks that you only do things
that make sense for that type. [Bindings and values](03-bindings-and-values.md) showed how to name values. This
chapter is about what those values can be.

Two ideas run through everything below. Sizes are explicit: there is no `int` whose width depends on the platform and
no `number` that is secretly a float, so layout and overflow behavior do not change when you cross-compile. And
conversions are explicit: VA never quietly turns an `i32` into an `i64`, or an integer into a float, because each such
conversion can lose information and the loss should be visible where it happens.

## Scalar types

| Type | Meaning |
| --- | --- |
| `i8` `i16` `i32` `i64` | signed integers of 8, 16, 32, and 64 bits |
| `u8` `u16` `u32` `u64` | unsigned integers of 8, 16, 32, and 64 bits |
| `isize` `usize` | signed and unsigned integers the width of a pointer |
| `f32` `f64` | 32-bit and 64-bit floating point |
| `bool` | `true` or `false` |
| `char` | one Unicode scalar value, 4 bytes |
| `str` | immutable UTF-8 text: a pointer plus a byte length |
| `void` | the unit type, mostly for functions that return nothing |

`isize` and `usize` are for sizes, lengths, and indexes. They are distinct types, not aliases for `i64` and `u64`, so
code that typechecks on a 64-bit host does not silently depend on that width. Wider types such as 128-bit integers
are not part of the language today. `bool` has exactly two values and no implicit conversion to or from integers, so
the C habit of treating `0` as false does not compile; conditions must be `bool` (see
[Functions and control flow](05-functions-and-control-flow.md)). `void` is the type of a function that returns nothing
useful, as in `fn main(): void`; it is also a value, so `return void` is allowed.

## Literals

Integer literals can be decimal, hexadecimal, octal, or binary, and underscores may separate digit groups. Float
literals use a decimal point or an exponent. Character literals use single quotes, have type `char`, and hold one
Unicode scalar value, so `'é'` is one `char` even though it is two bytes in UTF-8; cast with `i32(c)` for its code.
String literals use double quotes, have type `str`, and support the usual escapes: `\n`, `\t`, `\"`, `\\`, `\0` for a
NUL byte, and `\x` plus two hex digits for a raw byte.

```va
const fmt = @import("fmt")

fn main(): void {
    const a = 42
    const b = 0x2A
    const c = 0o52
    const d = 0b101010
    const population = 1_000_000
    const scaled = 1.5e2
    _ = fmt.println("{} {} {} {} {} {}", [a, b, c, d, population, scaled])
    _ = fmt.println("{} {} {}", ['a', i32('a'), i32('\n')])
    _ = fmt.println("tab\tnewline\nquote\" backslash\\", [])
    _ = fmt.println("{} {}", ["A\x42C", "a\0b".len])
}
```

Output:

```text
42 42 42 42 1000000 150
a 97 10
tab	newline
quote" backslash\
ABC 3
```

Note that `"a\0b"` has length 3: a `str` carries its length, so NUL bytes are ordinary content, not terminators.
Without an annotation, an integer literal is `i32` and a float literal is `f64`. A literal too large for `i32` widens
by value, to `i64` and then `u64`, so `u64(4294967296)` and a bare `const x = 4294967296` keep the full value instead
of truncating; a literal that fits no integer type is a compile error. With an annotation, the literal takes
that type if it fits; if it does not, as in this fragment, it is a compile error, not a silent wrap. The same check
rejects negative literals for unsigned types. An optional or error-union annotation counts through its payload, so
`const maybe: ?u64 = 5` types the literal as `u64`, and `const ratio: ?f32 = 0.1` types it as `f32`.

```va-fragment
const x: u8 = 256
```

```text
error[E0306]: integer literal 256 does not fit in u8
```

## No implicit conversions, explicit casts

VA does not convert between numeric types automatically, not even when it looks harmless. Adding an `i32` and an
`i64` is an error, shown under common mistakes. Implicit widening hides cost and rounding: a large `i64` converted to
`f64` loses precision, a float converted to an integer truncates, and a wide integer converted to a narrow one can
wrap. VA makes you write the conversion as `T(x)`, the target type applied to the value, as in Go.

```va
const fmt = @import("fmt")

fn main(): void {
    const a: i32 = 40
    const b: i64 = 2
    _ = fmt.println("{}", [i64(a) + b])
    _ = fmt.println("{} {}", [i32(42.9), f64(42)])
    _ = fmt.println("{} {}", [i32(-42.9), u8(300)])
}
```

Output:

```text
42
42 42
-42 44
```

Float to integer casts truncate toward zero for both signs and panic on NaN, infinity, or a value outside the target integer range. Integer to float casts produce the nearest representable
float, an approximation for very large integers. Narrowing integer casts keep the low bits, so `u8(300)` is `44`.
The cast is right there in the source, greppable and reviewable, which is the whole point.

Float arithmetic itself follows IEEE 754 exactly: `f32` is binary32, `f64` is binary64, rounding is to nearest
with ties to even, and every operation rounds to its declared type. The compiler never fuses a multiply and an
add into a fused multiply-add behind your back, never reassociates, and never substitutes an approximation, in
any build mode. Signed zero, infinities, NaN, and subnormal values (the tiny numbers below the smallest normal)
are all preserved. There is no dynamic rounding mode to set and no floating-point exception flags to read;
`math` reports domain and range results through the returned value alone. A constant folded at compile time
has exactly the bits the same expression produces at runtime:

```va
const fmt = @import("fmt")

const C: f64 = 0.1 * 0.2 + 0.3

fn main(): void | error {
    var a = 0.1
    var b = 0.2
    var c = 0.3
    const runtime = a * b + c
    const cb: u64 = @bit_cast(C)
    const rb: u64 = @bit_cast(runtime)
    const sub: f64 = @bit_cast(u64(1))
    const tiny = sub + sub
    const tb: u64 = @bit_cast(tiny)
    fmt.println("agree {} subnormal_bits {}", [cb == rb, tb])?
    return
}
```

```text
agree true subnormal_bits 2
```

The smallest subnormal doubled is the subnormal with bit pattern 2, not zero: gradual underflow is part of
the contract, and flush-to-zero hardware modes are outside it.

The same rule applies to assignment. Binding an `i32` value where an `i64` is annotated is an error, and the
diagnostic suggests the cast:

```va-fragment
const x = 42
const y: i64 = x
```

```text
error[E0300]: binding: expected i64, found i32. VA does not convert types automatically; convert explicitly, for example `i64(value)`, if that is what you meant
```

The only implicit conversions are safe by construction: array to slice, value to optional of that type, and pointer
to optional pointer, all covered below. For a second name for a type, declare a transparent alias with `type`, as in
this fragment; it is the same type, not a new one. For a genuinely distinct type, declare a `struct` instead, covered
with enums and methods later in the book.

```va-fragment
type Meters = f64
const distance: Meters = 42.5
const plain: f64 = distance
```

## Operators

The arithmetic operators are `+`, `-`, `*`, `/`, and `%`, plus unary `-`. Comparison operators are `==`, `!=`, `<`,
`<=`, `>`, and `>=`, and they produce a `bool`. Both operands must share a type, per the conversion rules above.

Integer division truncates toward zero and the remainder takes the sign of the dividend, as in C, Rust, and Go, so
`a == (a / b) * b + a % b` always holds. Boolean operators are `&&`, `||`, and `!`; `&&` and `||` short-circuit. One
caution: `||` is also the optional fallback spelling, as in `maybe || 7` (see
[Errors and optionals](07-errors-and-optionals.md)); the type of the left operand tells the two uses apart. Bitwise
operators are `&`, `|`, `^`, `~`, `<<`, and `>>`, most readable with binary literals.

```va
const fmt = @import("fmt")

fn main(): void {
    _ = fmt.println("{} {} {} {}", [7 / 2, 7 % 2, -7 / 2, -7 % 2])
    _ = fmt.println("{} {}", [7.0 / 2.0, 7.0 % 2.0])
    const a = true
    const b = false
    _ = fmt.println("{} {} {}", [a && b, a || b, !b])
    _ = fmt.println("{} {} {}", [1 < 2, 2 == 2, 2 != 2])
    _ = fmt.println("{} {} {}", [0b1100 & 0b1010, 0b1100 | 0b1010, 0b1100 ^ 0b1010])
    _ = fmt.println("{} {} {}", [1 << 5, 64 >> 2, ~0])
    var flags = 0b0101
    flags |= 0b0010
    flags <<= 1
    _ = fmt.println("{}", [flags])
}
```

Output:

```text
3 1 -3 -1
3.5 1
false true true
true true false
8 14 6
32 16 -1
14
```

## Overflow and bounds checks panic

Integer overflow is checked in every build mode: debug, release-safe,
release-small, and release-fast. Adding past the largest value of a type does
not wrap and does not produce undefined behavior: the program panics, prints
where it happened, and exits with code 101. The same rule covers subtraction,
multiplication, the compound forms `+=`, `-=`, and `*=`, and negating the
smallest value of a signed type.

```va
const fmt = @import("fmt")

fn main(): void {
    var x: i8 = 127
    x += 1
    _ = fmt.println("{}", [x])
}
```

Saved as `overflow.va` and run with `va run overflow.va`, it prints this and exits with status 101:

```text
thread 0 panicked: integer overflow at overflow.va:5:5

stack backtrace:
   0: main
```

Division and remainder are checked only; there are no wrapping or saturating
division operators. `/` and `%`, including the compound forms `/=` and `%=`,
panic on a zero divisor, with the message `division by zero`, and on the one
unrepresentable result: the smallest signed value divided or remaindered by
-1 panics with `integer overflow`, in every mode. The same expression at
compile time is a compile error instead. Indexing outside an array, slice, or
string panics with `index out of bounds`:

```va
const fmt = @import("fmt")

fn main(): void {
    const xs: [3]i32 = [10, 20, 30]
    var i = 3
    _ = fmt.println("{}", [xs[i]])
}
```

Saved as `bounds.va`, it prints `thread 0 panicked: index out of bounds at bounds.va:6:28`, followed by the same
backtrace, and exits with status 101.

A panic is a bug report, not control flow: the program reached a state the programmer did not intend, and stopping
loudly beats continuing with a wrapped number or a read from the wrong memory. Expected failures are values handled
with error unions and optionals, not panics.

There are three arithmetic contracts, each spelled in the operator. Checked
operators (`+`, `-`, `*`) panic on overflow. Wrapping operators (`+%`, `-%`,
`*%`) wrap around at the integer boundary. Saturating operators (`+|`, `-|`,
`*|`) clamp to the minimum or maximum. All three mean the same thing in every
build mode, so where wrapping is what you intend, for a hash or a hot loop,
write `+%` at that site and a reader can see it. Build modes trade speed,
size, and debug information (see the tooling chapter); they never change what
plain arithmetic means, and no mode emits undefined behavior for it. None of this changes the manual ownership contract from chapter 1: safe VA code can still double free and use freed memory through a manual allocator, in every mode.

Checked does not have to mean slow. For two common loop shapes, a slice sum (`total += xs[i]` over `for i in 0..xs.len`, with an `i64` total) and a slice map (`dst[i] = src[i] * 2 + 1` and similar constant multiply/add forms over `[]i64`), the compiler emits a runtime proof check once before the loop: element bounds, accumulator headroom, and for maps that `dst` and `src` do not partially overlap. When the proof holds, a wrapping-arithmetic clone of the loop runs and can vectorize; when it does not, the original checked loop runs and panics at exactly the element it would have anyway. The proof is a performance detail, not a semantic one: results and panics are identical in every build mode, and loops outside those shapes simply run checked. You do not need `+%` to get vectorized sums and maps, and writing `+%` still means you asked for wrapping.

## Arrays and slices

An array type is `[N]T`: a fixed number `N` of elements of type `T`, stored together as a value, with the length part
of the type, so `[3]i32` and `[4]i32` differ. Indexing is from zero and bounds checked. A bracket literal gets its
meaning from the expected type; without an annotation, same-typed values infer an array of matching length.

`N` is a compile-time constant and must be 0 or more; a negative length is a compile error whatever the element type.
There is no fixed limit on the number of elements. The limit is total size: an array type is rejected only when its
size in bytes exceeds the maximum object size, the largest `isize` value for the target. So `[100000001]u8` is a
valid type, and so is `[100000000]u64`, while an array whose bytes would overflow that bound is rejected with an
error naming the element count, the element size, and the maximum. In practice you will run out of memory long
before you reach the bound; it exists so size arithmetic can never wrap.

A slice type is `[]T`: a view over a run of elements, a pointer plus a length. It does not own its elements and must
not outlive its backing storage, which the compiler checks ([Memory](08-memory.md) has the full story). Treat a slice
as a window you look through, not a container you keep. An array converts to a slice implicitly, and `xs[lo..hi]`
slices half-open, covering indexes `lo` to `hi - 1`; either end may be omitted.

```va
const fmt = @import("fmt")

fn main(): void {
    const xs: [3]i32 = [10, 20, 30]
    var total = 0
    for x in xs {
        total += x
    }
    _ = fmt.println("{} {}", [xs[0], total])
    const view: []const i32 = xs[1..3]
    _ = fmt.println("{} {} {}", [view[0], view[1], view.len])
    const whole: []const i32 = xs
    const tail: []const i32 = xs[1..]
    const head: []const i32 = xs[..2]
    const empty: []i32 = []
    _ = fmt.println("{} {} {} {}", [whole.len, tail.len, head.len, empty.len])
    const inferred = [10, 20, 30]
    _ = fmt.println("{}", [inferred[2]])
}
```

Output:

```text
10 60
20 30 2
3 2 2 0
30
```

Writing through a mutable slice writes into the backing array, and elements of a `const` array cannot be assigned,
because mutability comes from the binding. That is why the slices above are annotated `[]const i32`: slicing a `const`
array yields a read-only view, and it does not bind as the mutable `[]i32`. A slice type can also say the view itself
is read-only in general: `[]const T` is a slice you cannot write through. A mutable `[]T` converts to `[]const T`
implicitly, which is how read-only APIs accept either. The reverse does not convert, and assigning through a `[]const T` is a compile error. Text bytes
are the common case: `mem.bytes_from_str` returns `[]const u8`, because the bytes belong to the string.

```va
const fmt = @import("fmt")

fn main(): void {
    var xs: [3]i32 = [10, 20, 30]
    xs[1] = 99
    var view: []i32 = xs[0..2]
    view[0] = 11
    _ = fmt.println("{} {} {}", [xs[0], xs[1], view.len])
}
```

Output:

```text
11 99 2
```

The one explicit way back from read-only is `@const_cast`. It removes constness from a value's type and changes
nothing at runtime: `[]const T` becomes `[]T`, including read-only slices nested inside an optional, array, tuple, or
record. Whether it needs `unsafe` depends on what is being cast. A value with no read-only slice in its type, such as
a number or an array, is copied by the cast, and mutating the copy cannot mutate the original, so that cast is safe.
Stripping a `[]const T` is different: a slice is a pointer plus a length, so the result can write through storage that
was promised read-only. That cast requires an `unsafe` block, where you assert the underlying storage really is
writable. Cast a string's bytes that way only when you know they are; casting the bytes of a string literal and
writing through them is exactly the kind of promise `unsafe` makes you own.

```va
const fmt = @import("fmt")

fn main(): void {
    const x = 40
    var y = @const_cast(x)
    y = y + 2
    var buf: [3]i32 = [1, 2, 3]
    const view: []const i32 = buf[0..3]
    var writable: []i32 = unsafe { @const_cast(view) }
    writable[0] = 40
    buf[1] = 2
    _ = fmt.println("{} {}", [y, buf[0] + buf[1]])
}
```

Output:

```text
42 42
```

Without the `unsafe` block, the slice cast is a compile error that says why. `@const_cast` never converts between
types: casting a `[]const i32` where a `[]u8` is expected is an error, and so is casting a `str`, which is not a
slice. Use `mem.bytes_from_str(s)` for the read-only byte view first. A named struct type keeps its fields, so
casting a whole struct cannot strip constness from a field inside it; cast the field itself.

Slices are the right parameter type for "some number of elements": the length travels with the pointer, so no separate
count can disagree with it (see [Functions and control flow](05-functions-and-control-flow.md)). A fixed array also has a
`.len`, its static size: `xs.len` above is 3.

## Vectors

`vec(T, N)` is a fixed-size vector of `N` lanes, where `T` is a numeric
scalar or `bool` and `N` is a power of two from 2 to 64. Vectors are
values: copying one copies every lane, and there is no address of a
single lane. Build one with a literal or by splatting one value into
every lane, index lanes with bounds checks, and combine vectors
elementwise. There is no implicit scalar broadcast: `v + 1` is an
error that names `@splat`.

```va
fn main(): i32 {
    const a = vec(i32, 4) { 1, 2, 3, 4 }
    const b = @splat(vec(i32, 4), 10)
    const c = a + b
    var e = a
    e[1] = 20
    if c[0] != 11 || c[3] != 14 || e[1] != 20 { return 1 }
    return 42
}
```

This exits with status 42. Arithmetic follows the scalar overflow
rules lane by lane, in every build mode: any lane that
overflows panics, division by a zero lane panics, a lane holding the
smallest signed value divided or remaindered by -1 panics, and out-of-range
shift counts panic. Wrapping operators (`+%`, `-%`, `*%`) wrap in
every mode, and saturating operators (`+|`, `-|`, `*|`, including
compound forms like `v -|= w`) clamp integer lanes and never panic.
Comparisons produce a mask, `vec(bool, N)`, and `&&`/`||` on masks
are elementwise with no short-circuit.

A mask is packed bits in memory: `vec(bool, 16)` is 2 bytes with
alignment 1, lane `i` is bit `i % 8` of byte `i / 8`, and
`@bit_cast` to a same-size integer or byte array exposes exactly
that layout on every target. Bits past lane `N - 1` in the last byte
are padding: every operation that produces a mask zeroes them, so
`@bit_cast` of `vec(bool, 4) { true, false, true, false }` to
`[1]u8` gives exactly `5`. A numeric vector's size is `N` times
the lane size and its alignment is that size up to 64 bytes, the
same on every target: `vec(f64, 8)` is 64 bytes, 64-aligned. That
alignment applies inside structs too: a struct holding a
`vec(f64, 8)` field is itself 64-aligned, with padding before the
field when earlier fields leave it misaligned. Allocators honor
alignments up to `mem.max_align`, which is 64 (see
[Memory](08-memory.md)).

Passing a vector to a function copies it, at every size, exactly
like passing a struct: a parameter holds the value the argument had
when it was evaluated, so a later argument, a global, or another
pointer writing the source during the call cannot change it.
Vectors up to 64 bytes travel as register values inside VA, wider
vectors travel through a caller-owned copy behind the scenes, and
either way the copy you wrote is the copy you get. Closures capture
vectors by copy, and a vector can be sent to a spawned thread as an
argument and returned from it, because it is plain copied data with
no pointers inside. Vectors are not C types, though: a vector
parameter or return on an `extern "c"` function, including an
exported `pub extern "c"` function, is a compile error. Pass a
pointer to the lanes or an array instead (see
[Systems programming and FFI](13-systems-and-ffi.md)).

Moving lanes between memory and a vector in safe code goes through
a slice. `@vec_load(vec(T, N), xs, offset)` reads `N` lanes starting
at `offset`, and `@vec_store(xs, offset, v)` writes them back. Both
check that `offset + N` does not pass the end of the slice, in every
build mode including release-fast, and panic with the offset, lane
count, and slice length when it would. The offset needs no
alignment: loading at offset 1 is defined behavior, not a panic and
not undefined behavior. A load accepts a read-only slice
(`[]const T`); a store needs a writable one, and storing into
`[]const T` is a compile error. For a mask, the slice holds scalar
`bool` values, one byte each: loading gathers them into packed
lanes and storing scatters them back as exactly 0 or 1 bytes.

```va
fn main(): i32 {
    var xs: [8]f32 = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0]
    const v = @vec_load(vec(f32, 4), xs[0..8], 1)
    @vec_store(xs[0..8], 4, v + @splat(vec(f32, 4), 10.0))
    if v[0] != 2.0 || v[3] != 5.0 { return 1 }
    if xs[4] != 12.0 || xs[7] != 15.0 { return 2 }
    return 42
}
```

This exits with status 42. Loading four lanes from a three-element
slice panics instead, in every mode:

```text
thread 0 panicked: index out of bounds: vector offset 0 with 4 lanes exceeds slice length 3
```

Raw vector access through a pointer (`*p`, `@unaligned_load`,
`@unaligned_store`, and the volatile forms) requires an `unsafe`
block, like scalar raw access, and the diagnostic names `@vec_load`
or `@vec_store` as the safe alternative. Inside `unsafe` you own
bounds, lifetime, and alignment: an aligned dereference of a
misaligned vector pointer is undefined behavior under the usual
unsafe rules, and `@unaligned_load` is the defined way to read
misaligned memory.

`@shuffle(a, b, mask)` builds a new vector by picking lanes from
two vectors of the same type: indices `0` to `N-1` come from `a`,
indices `N` to `2N-1` come from `b`, and a `-1` lane is a zero
lane, never an undefined one. The mask is a compile-time list, and
its length is the result lane count, a power of two from 2 to 64,
so a shuffle can widen or narrow as well as reorder.
`@select(mask, a, b)` picks each lane from `a` where the mask lane
is true and from `b` where it is false.

```va
fn main(): i32 {
    const a = vec(i32, 4) { 1, 2, 3, 4 }
    const b = vec(i32, 4) { 5, 6, 7, 8 }
    const s = @shuffle(a, b, [0, 5, -1, 2])
    if s[0] != 1 || s[1] != 6 || s[2] != 0 || s[3] != 3 { return 1 }
    const wide = @shuffle(a, b, [0, 1, 2, 3, 4, 5, 6, 7])
    if wide[7] != 8 { return 2 }
    const picked = @select(a < @splat(vec(i32, 4), 3), a, b)
    if picked[0] != 1 || picked[1] != 2 || picked[2] != 7 || picked[3] != 8 {
        return 3
    }
    return 42
}
```

This exits with status 42. A mask index outside `-1` to `2N-1`, a
mask that is not known at compile time, or a mask length that is
not a power of two is a compile error naming the problem.

Reductions collapse lanes to one scalar: `@reduce_add`,
`@reduce_mul`, `@reduce_min`, `@reduce_max`, `@reduce_and`,
`@reduce_or`, and `@reduce_xor`. They combine in one fixed pairwise
tree, adjacent pairs level by level, so four lanes reduce as
`(0 OP 1) OP (2 OP 3)`. That order is the semantics on every target
and in every mode; it is not left-to-right, and the compiler does
not reassociate. For float lanes each node is one IEEE operation
with no fused multiply-add, so the result is bit-identical across
targets. A NaN lane makes `@reduce_add` and `@reduce_mul` NaN, and
`@reduce_min` and `@reduce_max` also propagate NaN regardless of
where the NaN lane sits, unlike the scalar `math.min` and
`math.max`. Signed zero follows the tree: a sum of all `-0.0` lanes
is `-0.0`, `min(-0.0, +0.0)` is `-0.0`, and `max(-0.0, +0.0)` is
`+0.0`.

Integer `@reduce_add` and `@reduce_mul` check every node in every
build mode: if any node overflows, the reduction
panics, even when the mathematical total would fit. Reducing
`vec(i64, 4) { 9223372036854775807, 1, -1, 0 }` panics at the first
node, `9223372036854775807 + 1`, in release-fast exactly as in debug.
Use a wider lane type when the total needs the room. `@reduce_and`,
`@reduce_or`, and
`@reduce_xor` take integer or bool lanes; the other reductions
take numeric lanes.

```va
fn main(): i32 {
    const a = vec(f32, 4) { 1.0, 2.0, 3.0, 4.0 }
    const b = vec(f32, 4) { 5.0, 6.0, 7.0, 8.0 }
    const dot = @reduce_add(a * b)
    if dot != 70.0 { return 1 }
    const v = vec(f64, 4) { 1e20, 1.0, -1e20, 1.0 }
    if @reduce_add(v) != 0.0 { return 2 }
    return 42
}
```

A worked example: a dot product over slices, eight lanes at a time.
The accumulator is a vector, the loads are bounds-checked slice
loads, and one reduction at the end collapses the lanes. This
program is checked on every target the book checker covers, and the
result is the same on each, because the lane count is the value's
semantics, not the hardware's:

```va
fn dot(xs: []const f32, ys: []const f32): f32 {
    var acc = @splat(vec(f32, 8), 0.0)
    var i: usize = 0
    while i + 8 <= xs.len {
        acc = acc + @vec_load(vec(f32, 8), xs, i) * @vec_load(vec(f32, 8), ys, i)
        i = i + 8
    }
    return @reduce_add(acc)
}

fn main(): i32 {
    var xs: [16]f32
    var ys: [16]f32
    var i: usize = 0
    while i < 16 {
        xs[i] = f32(i + 1)
        ys[i] = 2.0
        i = i + 1
    }
    if dot(xs[0..16], ys[0..16]) != 272.0 { return 1 }
    return 42
}
```

This exits with status 42. Note what is not in the loop: no pointer
arithmetic, no alignment assumption, and no manual bounds proof.
`@vec_load` checks `i + 8` against the slice length on every
iteration, in every build mode.

Vectors are compile-time values too. Literals, `@splat`,
`@shuffle`, masks, elementwise and saturating operations,
`@select`, and reductions on compile-time vectors evaluate at
compile time, with exactly the same pairwise tree and overflow
rules: a lane or reduction node that would panic at runtime is a
compile error instead. Loading lanes from a slice with
`@vec_load` is a runtime operation, not a compile-time one.

```va
comptime const V = vec(i32, 4) { 1, 2, 3, 4 } + @splat(vec(i32, 4), 10)
comptime const S = @reduce_add(V)

fn main(): i32 {
    if V[1] != 12 || S != 50 { return 1 }
    return 42
}
```

A vector type is always legal, on every target. The width you
write is the value's semantics, not a hardware register size: on a
target with narrower registers, or none at all, the compiler splits
or scalarizes the operation behind the scenes, and the size,
alignment, and layout of the type do not change. `vec(f64, 16)`
compiles and runs the same on wasm32 and freestanding targets as on
x86_64. When you want to pick a width or a path based on the
hardware, `builtin.simd_bits` is the widest native vector register
in bits for the target as configured, as a `u16`: 128 on x86_64 and
aarch64, and 0 on targets with no baseline vector unit (wasm32,
riscv64, arm, x86), where vectors scalarize. `--cpu x86-64-v3`
reports 256 and `--cpu x86-64-v4` reports 512 (chapter 14). It is a target fact,
so a branch on it prunes like a branch on `builtin.os`, and it
never changes what a vector type means:

```va
const builtin = @import("builtin")

fn main(): i32 {
    if @size_of(vec(f64, 8)) != 64 || @align_of(vec(f64, 8)) != 64 {
        return 1
    }
    if builtin.simd_bits >= 128 {
        const v = @splat(vec(f64, 16), 2.0) + @splat(vec(f64, 16), 1.0)
        if @reduce_add(v) != 48.0 { return 2 }
    } else {
        if builtin.simd_bits != 0 { return 3 }
    }
    return 42
}
```

This exits with status 42 on every target. The second reduction in
the earlier example is the tree at work: `(1e20 + 1.0) + (-1e20 + 1.0)` is `0.0`, where a
left-to-right sum would give `1.0`. Common mistakes are writing `v + 1` and expecting a broadcast
(write `v + @splat(vec(i32, 4), 1)`), assuming hardware width (a
vector is a value, not a register size; the compiler legalizes it
for the target), expecting a left-to-right reduction, and expecting
scalar min/max NaN behavior from `@reduce_min` and `@reduce_max`.

## Strings are not byte slices

`str` has a `.len`, can be indexed, and can be sliced, but it is its own type, an immutable UTF-8 slice, not
interchangeable with `[]u8`. A `[]u8` is bytes that might mean anything; a `str` is bytes that are valid UTF-8 text,
so conversion from untrusted bytes happens at one explicit, checked boundary. Indexing gives a byte, not a character,
and `.len` counts bytes. Slice bounds must fall on UTF-8 character boundaries; a bound inside a character panics:

```va
const fmt = @import("fmt")

fn main(): void {
    const s: str = "hello"
    _ = fmt.println("{} {}", [s.len, s[1]])
    _ = fmt.println("{}", [s[1..3]])
}
```

Output:

```text
5 101
el
```

`s[1]` is `101`, the byte value of `e`. For ASCII, bytes and characters coincide; with multi-byte characters, byte
indexes can land mid-character, so real text processing iterates over code points with the `string`
package helpers (`char_count`, `decode`, `encode`) covered in [The standard library](11-standard-library.md). Slicing is a
view of the same bytes, with no copying and no terminator. NUL-terminated C strings are a separate FFI concern.
Status note: slicing at a bound inside a character does panic with exit code 101 today, but the panic message is
currently blank; the location it prints is the useful part.

## Tuples

A tuple type is `[T, U, ...]`: a fixed group of values that may have different types, sharing bracket syntax with
arrays; the expected type decides which a literal is, and a mixed-type literal with no expected type is a tuple.
Elements are read with `.0`, `.1`, and so on (out of range is a compile error), or destructured as in
[Bindings and values](03-bindings-and-values.md). Tuples have no methods and cannot grow; they suit small,
short-lived groupings, most often returning two values from a function.

```va
const fmt = @import("fmt")

fn divmod(a: i32, b: i32): [i32, i32] {
    return [a / b, a % b]
}

fn main(): void {
    const pair: [i32, str] = [42, "answer"]
    _ = fmt.println("{} {}", [pair.0, pair.1])
    const [n, word] = pair
    _ = fmt.println("{} {}", [n, word])
    const mixed = [42, "answer"]
    _ = fmt.println("{} {}", [mixed.0, mixed.1])
    const qr = divmod(43, 10)
    _ = fmt.println("{} {}", [qr.0, qr.1])
}
```

Output:

```text
42 answer
42 answer
42 answer
4 3
```

The declared return type is what makes the bracket literal in `divmod` a tuple rather than an array, and the
caller can bind the result without an annotation. Annotate a tuple binding when the annotation helps the reader.
When a grouping outlives one function, prefer a named `struct` with named fields; tuples are for the quick, local
case.

## A preview of optionals

An optional type is `?T`: either a `T` or the absence of one, written `null`. Optionals are how VA represents "maybe"
without sentinel values or null pointers. A plain `T` converts to `?T` implicitly, so present values need no
ceremony:

```va
const fmt = @import("fmt")

fn main(): void {
    const present: ?i32 = 42
    const absent: ?i32 = null
    if (present) |v| {
        _ = fmt.println("present {}", [v])
    } else {
        _ = fmt.println("absent", [])
    }
    if (absent) |v| {
        _ = fmt.println("present {}", [v])
    } else {
        _ = fmt.println("absent", [])
    }
}
```

Output:

```text
present 42
absent
```

`if (present) |v|` tests for presence and binds the inner value, a plain `i32` in that branch, so the absent case can
never be used as a number. The full treatment, including the `||` fallback and the `.?` assert-present operator, is
in [Errors and optionals](07-errors-and-optionals.md). Status note: `maybe || 7` currently works when present but
panics when `null` instead of producing the fallback, so use the `if` form until that is fixed.

## A preview of pointers

A pointer type is `*T`: the address of a single `T`. Pointers are never null; a pointer that might be absent is an
optional pointer, `?*T`. There is no pointer arithmetic on `*T`. For runs of elements there are two more forms:
`[*]T`, a many-pointer with no length, and `[*:0]u8`, a many-pointer to bytes terminated by a zero byte, which is the
shape of a C string.

Taking an address uses `&`, and dereferencing uses prefix `*`. Raw pointer dereference requires an `unsafe` block,
because the compiler cannot prove a raw pointer is valid the way it proves a slice is in bounds:

```va
const fmt = @import("fmt")

fn main(): void {
    var x = 41
    const p: *i32 = &x
    unsafe {
        *p += 1
    }
    _ = fmt.println("{}", [x])
}
```

Output:

```text
42
```

Prefer slices, which carry their length and are checked, over many-pointers, which carry neither; pointers earn their
place at hardware and FFI boundaries. [Memory](08-memory.md) gives the full account of `unsafe`. To see what the
compiler makes of these types, `va dump --mir`, `va dump --llvm`, and `va dump --asm` print the intermediate forms.

## Common mistakes

Mixing numeric types and expecting a quiet conversion. The fix is an explicit cast on one side, chosen so the result
type is the one you meant:

```va-fragment
const a: i32 = 40
const b: i64 = 2
const total = a + b
```

```text
error[E0305]: arithmetic on i32 and i64; operands must share a numeric type, no implicit conversion
```

Adding a number and a `bool`, C style. VA has no truthy integers:

```va-fragment
const x = 1
const y = x + true
```

```text
error[E0305]: arithmetic on i32 and bool; operands must share a numeric type, no implicit conversion
```

Treating text as bytes, or bytes as text. Convert explicitly at the boundary where validity is checked:

```va-fragment
const bytes: []u8 = "abc"
```

```text
error[E0300]: binding: expected []u8, found str. These are different types and VA does not convert between them automatically
```

Writing through a read-only slice view. `[]const T` can be read and
passed onward, but not assigned through:

```va-fragment
var buf: [3]i32 = [1, 2, 3]
const view: []const i32 = buf[0..3]
view[0] = 9
```

```text
error[E0307]: assignment through an immutable slice is not allowed
```

The same rule covers a field of an element: when `T` is a struct,
`view[0].field = ...` is rejected too, because the write still goes
through the read-only view. Keep a mutable `[]T` view if you need to
write, and hand out `[]const T` when you do not. If you know the
storage behind a read-only view is writable, say so explicitly with
`unsafe { @const_cast(view) }`.

Adding a scalar to a vector and expecting it to broadcast. Vectors combine lane by lane, so splat first:

```va-fragment
const v = vec(i32, 4) { 1, 2, 3, 4 }
const w = v + 1
```

```text
error[E0305]: cannot add i32 to vec(i32, 4). Broadcast the scalar first: v + @splat(vec(i32, 4), 1)
```

Each diagnostic names the rule and usually spells out the fix; `va explain E0300` gives the longer version. The
compact reference for every type form here is [Appendix A](appendix-a-syntax.md).

## Summary

- Integers are sized and explicit: `i8` to `i64`, `u8` to `u64`, plus `isize` and `usize`. Floats are `f32` and `f64`. There is no `int` and no `number`.
- Literals come in decimal, hex `0x2A`, octal `0o52`, and binary `0b101010`, with `_` separators. Unannotated, integers are `i32`, widening to `i64` then `u64` when the value needs it, and floats are `f64`. Character literals hold a code; string literals are `str`.
- There are no implicit numeric conversions. Convert with a cast, `T(x)`. Float to integer casts truncate toward zero, and narrowing integer casts keep the low bits.
- `bool` is separate from integers, and `char` is one Unicode scalar value. Logic is `&&`, `||`, and `!`; bitwise operators are `&`, `|`, `^`, `~`, `<<`, and `>>`.
- Integer division truncates toward zero: `-7 / 2` is `-3` and `-7 % 2` is `-1`.
- Overflow, division by zero, the smallest signed value divided or remaindered by -1, and out-of-bounds indexing panic with exit code 101 in every build mode. Plain arithmetic never wraps silently; wrapping (`+%`) and saturating (`+|`) are explicit operators.
- `[N]T` is an array value with the length in the type. `[]T` is a slice: a checked view with pointer and length. `[]const T` is the read-only form; `[]T` converts to it implicitly. `xs[lo..hi]` slices, half-open.
- `str` is immutable UTF-8 text, not `[]u8`. Its `.len` counts bytes and indexing yields a byte.
- `[T, U]` is a tuple, read with `.0` and `.1` or destructured. The expected type decides whether a bracket literal is a tuple or an array.
- `vec(T, N)` is a fixed-size vector value with power-of-two lanes. Arithmetic is elementwise with no scalar broadcast, `@vec_load` and `@vec_store` move lanes through slices with bounds checks in every mode, `@shuffle` and `@select` rearrange lanes, and reductions combine in a fixed pairwise tree.
- `?T` is an optional, tested and unwrapped with `if (v) |x|`. `*T` is a non-null pointer, and raw dereference needs `unsafe`.

Next, [Functions and control flow](05-functions-and-control-flow.md) puts these values to work: defining functions,
branching, and looping.

## Exercises

1. Print `42` four times, once each from a decimal, hex, octal, and binary literal, then print `1_000_000` and `1.5e2`.
2. Declare a `u8` holding `200` and another holding `100`. Print their sum by casting both to `u16` first. What happens if you add them as `u8` values instead? Explain the difference.
3. Build an array of five `i32` scores, take a slice of the middle three, and print the slice length and its first element. Then write through the slice and print the original array element to prove they share storage.
4. Write a `divmod` function that returns a tuple, destructure the result in `main`, and print both parts for `-7` and `2`. Check the signs against the division rules in this chapter.
5. Declare a `?i32` that starts as `null`, print a message for each branch of an `if (v) |x|` test, then assign it a value and test again.
6. Load four `f32` lanes from an eight-element array at offset 1 with `@vec_load`, add a splatted `10.0`, store the result back at offset 4 with `@vec_store`, and print the array through a slice. Then reduce the loaded vector with `@reduce_add` and check the sum by hand, pairwise.
