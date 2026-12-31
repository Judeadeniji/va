D-MET-3 intrinsics end to end: type arguments survive HIR/MIR/codegen,
arity and operand misuse are diagnostics, never silent zeroes.

  $ cat > sizes.va <<'EOF'
  > struct P { a: i32, b: i64 }
  > fn main(): i32 {
  >     return i32(@size_of(u8)) + i32(@size_of([4]i32)) + i32(@align_of(i64)) +
  >         i32(@offset_of(P, b)) + 9
  > }
  > EOF
  $ ../../src/main.exe run sizes.va; echo "exit=$?"
  exit=42
  $ cat > info.va <<'EOF'
  > fn main(): i32 {
  >     const info = @type_info(i64)
  >     return i32(info.size) + i32(info.align) + 26
  > }
  > EOF
  $ ../../src/main.exe run info.va; echo "exit=$?"
  exit=42
  $ cat > casts.va <<'EOF'
  > fn main(): i32 {
  >     const x: u8 = @truncate(i32(300))
  >     const y: i32 = @int_cast(x)
  >     const z: u32 = @bit_cast(y)
  >     return i32(z) - 2
  > }
  > EOF
  $ ../../src/main.exe run casts.va; echo "exit=$?"
  exit=42
  $ cat > bits.va <<'EOF'
  > fn main(): i32 {
  >     return @clz(i32(1)) + @ctz(i32(8)) + @pop_count(i32(7)) +
  >         i32(@byte_swap(i16(1)) / 256) + 4
  > }
  > EOF
  $ ../../src/main.exe run bits.va; echo "exit=$?"
  exit=42
  $ cat > volatile.va <<'EOF'
  > fn main(): i32 {
  >     var x: i32 = 0
  >     @volatile_store(&x, 42)
  >     return @volatile_load(&x)
  > }
  > EOF
  $ ../../src/main.exe run volatile.va; echo "exit=$?"
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> volatile.va:2:12
    |
  2 |     var x: i32 = 0
    |            ^^^
  exit=42
  $ echo 'fn main(): i32 { const x: i32 = @int_cast(1, 2)
  >     return x }' > arity.va
  $ ../../src/main.exe run arity.va; echo "exit=$?"
  error[E0318]: @int_cast takes 1 argument(s), got 2
    --> arity.va:1:33
    |
  1 | fn main(): i32 { const x: i32 = @int_cast(1, 2)
    |                                 ^^^^^^^^^^^^^^^
  exit=1
  $ echo 'struct P { a: i32 }
  > fn main(): i32 { return i32(@offset_of(P, z)) }' > offset.va
  $ ../../src/main.exe run offset.va; echo "exit=$?"
  error[E0203]: unknown field `z` in P
    --> offset.va:2:43
    |
  2 | fn main(): i32 { return i32(@offset_of(P, z)) }
    |                                           ^
  exit=1

@name_of names a declaration, unevaluated, as the last identifier
written. @variant_of names the variant of an enum value. Both are
compile-time constants.

  $ cat > name_of.va <<'EOF'
  > const builtin = @import("builtin")
  > const collections = @import("collections")
  > const fmt = @import("fmt")
  > const io = @import("io")
  > const mem = @import("mem")
  > const thread = @import("thread")
  > const f = @import("fmt")
  > struct Point { pub x: i32, pub y: i32 }
  > enum Color { Red, Green }
  > enum(error) Problem { Missing, Broken }
  > type UserId = i32
  > const P = Point
  > fn Box(T: type): type {
  >     return struct { items: []T, len: usize }
  > }
  > const IntBox = Box(i32)
  > fn max(T: type, a: T, b: T): T {
  >     if a > b { return a }
  >     return b
  > }
  > fn add(a: i32, b: i32): i32 { return a + b }
  > const limit: i32 = 10
  > var counter: i32 = 0
  > struct Counter { pub n: i32 }
  > fn bump(self: Counter): i32 { return self.n }
  > comptime const field_name: str = @name_of(Point.x)
  > comptime const box_name: str = @name_of(Box(i32))
  > comptime const int_name: str = @name_of(i32)
  > fn generic_name(T: type, value: T): str {
  >     _ = value
  >     return @name_of(T)
  > }
  > fn show(size: i32): void | io.IoError {
  >     const count: i32 = size
  >     var total: i32 = count
  >     const p = Point { x: 1, y: 2 }
  >     const c = Counter { n: 3 }
  >     const color = Color.Green
  >     var buf: [4]i32 = [0, 0, 0, 0]
  >     var xs = collections.List(i32).on_buf(buf[0..4])
  >     fmt.println("{} {} {} {} {} {} {} {} {} {} {} {} {} {} {}", [@name_of(Point), @name_of(Color), @name_of(UserId), @name_of(P), @name_of(Box), @name_of(IntBox), @name_of(max), @name_of(add), @name_of(limit), @name_of(counter), @name_of(count), @name_of(total), @name_of(size), @name_of(p.x), @name_of(Point.x)])?
  >     fmt.println("{} {} {} {} {} {} {} {} {} {} {} {} {} {}", [@name_of(c.bump), @name_of(Color.Green), @name_of(color), @variant_of(color), @variant_of(Problem.Missing), @name_of(fmt), @name_of(fmt.println), @name_of(f.println), @name_of(builtin.os), @name_of(builtin.Os), @name_of(mem.Allocator), @name_of(mem.alloc_slice), @name_of(thread.spawn), @name_of(i32)])?
  >     fmt.println("{} {} {} {} {} {} {} {}", [field_name, box_name, int_name, @name_of(Box(i32)), @name_of(collections.List(i32)), @name_of(xs.push), @name_of(xs.push), generic_name(i32, 1)])?
  >     return
  > }
  > fn main(): void | io.IoError {
  >     show(1)?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run name_of.va
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> name_of.va:22:14
     |
  22 | const limit: i32 = 10
     |              ^^^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> name_of.va:23:14
     |
  23 | var counter: i32 = 0
     |              ^^^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> name_of.va:34:18
     |
  34 |     const count: i32 = size
     |                  ^^^
  warning[W0022]: `total` is declared with `var` but never changed; use `const` so readers know it stays put
     --> name_of.va:35:9
     |
  35 |     var total: i32 = count
     |         ^^^^^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> name_of.va:35:16
     |
  35 |     var total: i32 = count
     |                ^^^
  warning[W0022]: `buf` is declared with `var` but never changed; use `const` so readers know it stays put
     --> name_of.va:39:9
     |
  39 |     var buf: [4]i32 = [0, 0, 0, 0]
     |         ^^^
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
     --> name_of.va:40:9
     |
  40 |     var xs = collections.List(i32).on_buf(buf[0..4])
     |         ^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> name_of.va:44:5
     |
  44 |     return
     |     ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> name_of.va:48:5
     |
  48 |     return
     |     ^^^^^^
  Point Color UserId P Box IntBox max add limit counter count total size x x
  bump Green color Green Missing fmt println println os Os Allocator alloc_slice spawn i32
  x Box i32 Box List push push T

A call operand is rejected without checking it as a call, so no
argument mismatch leaks out of an unevaluated operand.

  $ cat > name_of_call.va <<'EOF'
  > fn side(): i32 { return 1 }
  > fn takes(x: i32): i32 { return x }
  > fn main(): i32 {
  >     const a = @name_of(side())
  >     const b = @name_of(takes(side))
  >     if a == b { return 42 }
  >     return 1
  > }
  > EOF
  $ ../../src/main.exe check name_of_call.va; echo "exit=$?"
  error[E0318]: @name_of does not call its operand. Write the declaration name without parentheses, for example `@name_of(side)`. The one call form it accepts is a generic type, for example `@name_of(List(i32))` where `List` is a type function returning `type`
    --> name_of_call.va:4:24
    |
  4 |     const a = @name_of(side())
    |                        ^^^^^^
  error[E0318]: @name_of does not call its operand. Write the declaration name without parentheses, for example `@name_of(takes)`. The one call form it accepts is a generic type, for example `@name_of(List(i32))` where `List` is a type function returning `type`
    --> name_of_call.va:5:24
    |
  5 |     const b = @name_of(takes(side))
    |                        ^^^^^^^^^^^
  exit=1

Safe @bit_cast cannot forge invalid values or expose padding.

  $ cat > bitcast_safe.va <<'EOF'
  > struct Tight { pub a: u32, pub b: u32 }
  > fn main(): i32 {
  >     const f: f32 = @bit_cast(u32(1065353216))
  >     const bytes: [4]u8 = @bit_cast(u32(42))
  >     const tight: Tight = @bit_cast(u64(42))
  >     if f == 1.0 && bytes[0] == 42 && tight.a == 42 { return 42 }
  >     return 1
  > }
  > EOF
  $ for mode in debug release-safe release-fast release-small; do ../../src/main.exe run --mode $mode bitcast_safe.va; echo "$mode exit=$?"; done
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> bitcast_safe.va:6:8
    |
  6 |     if f == 1.0 && bytes[0] == 42 && tight.a == 42 { return 42 }
    |        ^^^^^^^^
  debug exit=42
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> bitcast_safe.va:6:8
    |
  6 |     if f == 1.0 && bytes[0] == 42 && tight.a == 42 { return 42 }
    |        ^^^^^^^^
  release-safe exit=42
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> bitcast_safe.va:6:8
    |
  6 |     if f == 1.0 && bytes[0] == 42 && tight.a == 42 { return 42 }
    |        ^^^^^^^^
  release-fast exit=42
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> bitcast_safe.va:6:8
    |
  6 |     if f == 1.0 && bytes[0] == 42 && tight.a == 42 { return 42 }
    |        ^^^^^^^^
  release-small exit=42
  $ cat > bitcast_bad.va <<'EOF'
  > enum Color { Red, Green }
  > struct Padded { pub a: u8, pub b: u32 }
  > fn main(): i32 {
  >     const a: bool = @bit_cast(u8(2))
  >     const b: Color = @bit_cast(u32(99))
  >     const c: *i32 = @bit_cast(usize(16))
  >     const d: []i32 = @bit_cast(u64(16))
  >     const e: Padded = @bit_cast(u64(0))
  >     _ = a
  >     _ = b
  >     _ = c
  >     _ = d
  >     _ = e
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check bitcast_bad.va 2>&1 | grep -c 'error\[E0400\]'; echo "exit=$?"
  5
  exit=0
  $ cat > bitcast_unsafe.va <<'EOF'
  > fn main(): i32 {
  >     const b: bool = unsafe { @bit_cast(u8(1)) }
  >     if b { return 42 }
  >     return 1
  > }
  > EOF
  $ ../../src/main.exe run bitcast_unsafe.va; echo "exit=$?"
  exit=42

Plain float-to-integer casts panic instead of emitting poison.

  $ cat > float_cast_ok.va <<'EOF'
  > fn main(): i32 { return i32(42.9) }
  > EOF
  $ for mode in debug release-safe release-fast release-small; do ../../src/main.exe run --mode $mode float_cast_ok.va; echo "$mode exit=$?"; done
  debug exit=42
  release-safe exit=42
  release-fast exit=42
  release-small exit=42
  $ for expr in 'i32(1e30)' 'i32(-1e30)' 'i32(u32(-1.0))' 'i32(0.0 / 0.0)'; do printf 'fn main(): i32 { return %s }\n' "$expr" > float_cast_bad.va; for mode in debug release-safe release-fast release-small; do ../../src/main.exe run --mode $mode float_cast_bad.va >/dev/null 2>&1; echo "$expr $mode exit=$?"; done; done
  i32(1e30) debug exit=101
  i32(1e30) release-safe exit=101
  i32(1e30) release-fast exit=101
  i32(1e30) release-small exit=101
  i32(-1e30) debug exit=101
  i32(-1e30) release-safe exit=101
  i32(-1e30) release-fast exit=101
  i32(-1e30) release-small exit=101
  i32(u32(-1.0)) debug exit=101
  i32(u32(-1.0)) release-safe exit=101
  i32(u32(-1.0)) release-fast exit=101
  i32(u32(-1.0)) release-small exit=101
  i32(0.0 / 0.0) debug exit=101
  i32(0.0 / 0.0) release-safe exit=101
  i32(0.0 / 0.0) release-fast exit=101
  i32(0.0 / 0.0) release-small exit=101

String slices panic on mid-character bounds.

  $ cat > utf8_slice.va <<'EOF'
  > fn main(): i32 {
  >     const s: str = "héllo"
  >     const a = s[0..1]
  >     const b = s[1..3]
  >     const c = s[3..6]
  >     return i32(a.len + b.len + c.len) + 36
  > }
  > EOF
  $ for mode in debug release-safe release-fast release-small; do ../../src/main.exe run --mode $mode utf8_slice.va; echo "$mode exit=$?"; done
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> utf8_slice.va:2:14
    |
  2 |     const s: str = "héllo"
    |              ^^^
  debug exit=42
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> utf8_slice.va:2:14
    |
  2 |     const s: str = "héllo"
    |              ^^^
  release-safe exit=42
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> utf8_slice.va:2:14
    |
  2 |     const s: str = "héllo"
    |              ^^^
  release-fast exit=42
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> utf8_slice.va:2:14
    |
  2 |     const s: str = "héllo"
    |              ^^^
  release-small exit=42
  $ for range in '0..2' '2..6' '2..2'; do printf 'fn main(): i32 { const s: str = "héllo"\n const t = s[%s]\n return i32(t.len) }\n' "$range" > utf8_bad.va; for mode in debug release-safe release-fast release-small; do ../../src/main.exe run --mode $mode utf8_bad.va >/dev/null 2>&1; echo "$range $mode exit=$?"; done; done
  0..2 debug exit=101
  0..2 release-safe exit=101
  0..2 release-fast exit=101
  0..2 release-small exit=101
  2..6 debug exit=101
  2..6 release-safe exit=101
  2..6 release-fast exit=101
  2..6 release-small exit=101
  2..2 debug exit=101
  2..2 release-safe exit=101
  2..2 release-fast exit=101
  2..2 release-small exit=101

Slicing const places keeps constness.

  $ cat > const_slice.va <<'EOF'
  > struct S { pub xs: [2]i32 }
  > const global_xs: [2]i32 = [40, 2]
  > fn main(): i32 {
  >     const xs: [2]i32 = [40, 2]
  >     const view: []const i32 = xs[0..2]
  >     const s = S { xs: [40, 2] }
  >     const field_view: []const i32 = s.xs[0..2]
  >     const global_view: []const i32 = global_xs[0..2]
  >     var backing: [2]i32 = [40, 2]
  >     const held = backing[0..2]
  >     const held_view: []const i32 = held[0..2]
  >     var mutable: [2]i32 = [40, 2]
  >     var mutable_view = mutable[0..2]
  >     mutable_view[0] = 40
  >     return view[0] + field_view[1] + global_view[1] + held_view[1] + mutable_view[1] - 6
  > }
  > EOF
  $ for mode in debug release-safe release-fast release-small; do ../../src/main.exe run --mode $mode const_slice.va; echo "$mode exit=$?"; done
  warning[W0022]: `backing` is declared with `var` but never changed; use `const` so readers know it stays put
    --> const_slice.va:9:9
    |
  9 |     var backing: [2]i32 = [40, 2]
    |         ^^^^^^^
  warning[W0022]: `mutable` is declared with `var` but never changed; use `const` so readers know it stays put
     --> const_slice.va:12:9
     |
  12 |     var mutable: [2]i32 = [40, 2]
     |         ^^^^^^^
  debug exit=42
  warning[W0022]: `backing` is declared with `var` but never changed; use `const` so readers know it stays put
    --> const_slice.va:9:9
    |
  9 |     var backing: [2]i32 = [40, 2]
    |         ^^^^^^^
  warning[W0022]: `mutable` is declared with `var` but never changed; use `const` so readers know it stays put
     --> const_slice.va:12:9
     |
  12 |     var mutable: [2]i32 = [40, 2]
     |         ^^^^^^^
  release-safe exit=42
  warning[W0022]: `backing` is declared with `var` but never changed; use `const` so readers know it stays put
    --> const_slice.va:9:9
    |
  9 |     var backing: [2]i32 = [40, 2]
    |         ^^^^^^^
  warning[W0022]: `mutable` is declared with `var` but never changed; use `const` so readers know it stays put
     --> const_slice.va:12:9
     |
  12 |     var mutable: [2]i32 = [40, 2]
     |         ^^^^^^^
  release-fast exit=42
  warning[W0022]: `backing` is declared with `var` but never changed; use `const` so readers know it stays put
    --> const_slice.va:9:9
    |
  9 |     var backing: [2]i32 = [40, 2]
    |         ^^^^^^^
  warning[W0022]: `mutable` is declared with `var` but never changed; use `const` so readers know it stays put
     --> const_slice.va:12:9
     |
  12 |     var mutable: [2]i32 = [40, 2]
     |         ^^^^^^^
  release-small exit=42
  $ cat > const_slice_bad.va <<'EOF'
  > struct S { pub xs: [2]i32 }
  > const global_xs: [2]i32 = [1, 2]
  > fn main(): i32 {
  >     const xs: [2]i32 = [1, 2]
  >     var a = xs[0..2]
  >     a[0] = 42
  >     const s = S { xs: [1, 2] }
  >     var b = s.xs[0..2]
  >     b[0] = 42
  >     var c = global_xs[0..2]
  >     c[0] = 42
  >     var backing: [2]i32 = [1, 2]
  >     const held = backing[0..2]
  >     var d = held[0..2]
  >     d[0] = 42
  >     var p = &xs[0]
  >     p[0] = 42
  >     return xs[0]
  > }
  > EOF
  $ ../../src/main.exe check const_slice_bad.va 2>&1 | grep -Eo 'error\[E[0-9]+\]' | sort | uniq -c
        4 error[E0307]
        1 error[E0400]

Discarded errors are compile errors; explicit discard is allowed.

  $ cat > discard_error.va <<'EOF'
  > enum(error) E { Bad }
  > fn f(): i32 | E { return E.Bad }
  > fn main(): i32 {
  >     f()
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check discard_error.va 2>&1 | grep -c 'error\[E0310\]'
  1
  $ cat > discard_error_ok.va <<'EOF'
  > enum(error) E { Bad }
  > fn f(): i32 | E { return E.Bad }
  > fn main(): i32 {
  >     _ = f()
  >     return 42
  > }
  > EOF
  $ for mode in debug release-safe release-fast release-small; do ../../src/main.exe run --mode $mode discard_error_ok.va; echo "$mode exit=$?"; done
  debug exit=42
  release-safe exit=42
  release-fast exit=42
  release-small exit=42

@const_cast removes constness from a value's type. A value with no
read-only slice in its type is copied unchanged, so that cast is
safe: mutating the copy cannot mutate the original.

  $ cat > const_cast_safe.va <<'EOF'
  > fn main(): i32 {
  >     const x = 40
  >     var y = @const_cast(x)
  >     y = y + 2
  >     const xs: [3]i32 = [1, 2, 3]
  >     var copy = @const_cast(xs)
  >     copy[0] = 9
  >     var buf: [2]i32 = [40, 2]
  >     const view: []i32 = buf[0..2]
  >     var same = @const_cast(view)
  >     same[0] = 40
  >     buf[1] = 2
  >     const widened: i64 = @const_cast(42)
  >     return y + xs[0] - 1 + buf[0] - 40 + i32(widened) - 42
  > }
  > EOF
  $ ../../src/main.exe run const_cast_safe.va; echo "exit=$?"
  exit=42

Stripping a read-only slice hands out a writable view, so it
requires unsafe: the programmer asserts the storage is writable.

  $ cat > const_cast_slice.va <<'EOF'
  > fn main(): i32 {
  >     var buf: [3]i32 = [1, 2, 3]
  >     const view: []const i32 = buf[0..3]
  >     var writable: []i32 = unsafe { @const_cast(view) }
  >     writable[0] = 40
  >     buf[1] = 2
  >     return buf[0] + buf[1]
  > }
  > EOF
  $ for mode in debug release-safe release-fast release-small; do ../../src/main.exe run --mode $mode const_cast_slice.va; echo "$mode exit=$?"; done
  debug exit=42
  release-safe exit=42
  release-fast exit=42
  release-small exit=42
  $ cat > const_cast_slice_safe.va <<'EOF'
  > fn main(): i32 {
  >     var buf: [3]i32 = [1, 2, 3]
  >     const view: []const i32 = buf[0..3]
  >     var writable: []i32 = @const_cast(view)
  >     writable[0] = 40
  >     buf[1] = 2
  >     return buf[0]
  > }
  > EOF
  $ ../../src/main.exe run const_cast_slice_safe.va; echo "exit=$?"
  error[E0400]: @const_cast of []const i32 requires an unsafe block: the result, []i32, can write through storage that was read-only. Wrap it in `unsafe { ... }` only when you know the underlying storage really is writable
    --> const_cast_slice_safe.va:4:27
    |
  4 |     var writable: []i32 = @const_cast(view)
    |                           ^^^^^^^^^^^^^^^^^
  exit=1

Read-only slices nested in optionals and tuples strip too, and the
cast works inside a generic instantiation, which is how a
[]const RetiredList(T) destination becomes writable for mem.copy.

  $ cat > const_cast_nested.va <<'EOF'
  > const mem = @import("mem")
  > fn Retired(T: type): type { return struct { items: []T, cap: usize } }
  > fn copy_retired(T: type, dst: []const Retired(T), src: []const Retired(T)): void {
  >     mem.copy(Retired(T), unsafe { @const_cast(dst) }, src)
  > }
  > fn main(): i32 {
  >     var buf: [2]i32 = [20, 22]
  >     const view: []const i32 = buf[0..2]
  >     const maybe: ?[]const i32 = view
  >     const out: ?[]i32 = unsafe { @const_cast(maybe) }
  >     out.?[0] = 20
  >     const pair: [[]const i32, i32] = [view, 2]
  >     var pair2 = unsafe { @const_cast(pair) }
  >     pair2.0[1] = 20
  >     buf[0] = 20
  >     var a: [1]Retired(i32) = [{ items: [], cap: 0 }]
  >     var b: [1]Retired(i32) = [{ items: [], cap: 0 }]
  >     b[0].cap = 0
  >     copy_retired(i32, a[0..1], b[0..1])
  >     a[0].cap = a[0].cap
  >     return buf[0] + buf[1] + pair2.1 + i32(a[0].cap)
  > }
  > EOF
  $ ../../src/main.exe run const_cast_nested.va; echo "exit=$?"
  exit=42

A named type keeps its fields, str is not a slice, and the cast
never converts between types: each is a plain error naming the fix.

  $ cat > const_cast_named.va <<'EOF'
  > struct View { xs: []const i32 }
  > fn main(): i32 {
  >     var buf: [1]i32 = [42]
  >     buf[0] = 42
  >     const v: View = { xs: buf[0..1] }
  >     var w = unsafe { @const_cast(v) }
  >     return w.xs[0]
  > }
  > EOF
  $ ../../src/main.exe check const_cast_named.va 2>&1 | grep -o 'error\[E[0-9]*\]: @const_cast cannot remove constness from inside View[^.]*'
  error[E0318]: @const_cast cannot remove constness from inside View, because a named type keeps its fields
  $ cat > const_cast_str.va <<'EOF'
  > fn main(): i32 {
  >     const s = "hi"
  >     var b = unsafe { @const_cast(s) }
  >     return i32(b.len)
  > }
  > EOF
  $ ../../src/main.exe check const_cast_str.va 2>&1 | grep -o 'error\[E[0-9]*\]: @const_cast does not convert str to bytes'
  error[E0318]: @const_cast does not convert str to bytes
  $ cat > const_cast_mismatch.va <<'EOF'
  > fn main(): i32 {
  >     var buf: [1]i32 = [42]
  >     buf[0] = 42
  >     const view: []const i32 = buf[0..1]
  >     var b: []u8 = unsafe { @const_cast(view) }
  >     return i32(b.len)
  > }
  > EOF
  $ ../../src/main.exe check const_cast_mismatch.va 2>&1 | grep -c 'error\[E0318\]: @const_cast gives \[\]i32, which does not match the expected \[\]u8'
  1

The cast does not launder provenance: a frame slice cast to
writable still cannot escape its function.

  $ cat > const_cast_escape.va <<'EOF'
  > fn leak(): []i32 {
  >     var buf: [2]i32 = [40, 2]
  >     buf[0] = 40
  >     const view: []const i32 = buf[0..2]
  >     return unsafe { @const_cast(view) }
  > }
  > fn main(): i32 { return leak()[0] }
  > EOF
  $ ../../src/main.exe check const_cast_escape.va 2>&1 | grep -c 'error\[E0510\]'
  1
