let show label source =
  print_endline (label ^ ":");
  Test_harness.print_hir_errors source

(* Array lengths pin the exact comptime value: a wrong value makes the
   array literal length mismatch. *)
let%expect_test "comptime const values" =
  show "local comptime const as comptime arg and array length"
    {|fn f(comptime n: i32): i32 { return n }
fn main(): i32 {
    comptime const N = 4
    var a: [N]u8 = [0, 0, 0, 0]
    return f(N) + i32(a.len)
}
|};
  show "local comptime const runtime initializer"
    {|fn main(): i32 {
    var x: i32 = 1
    comptime const N = x + 41
    return N
}
|};
  show "local plain const visible in comptime"
    {|fn f(comptime n: i32): i32 { return n }
fn main(): i32 {
    const N = 4
    comptime const M = N
    var a: [M]u8 = [0, 0, 0, 0]
    return f(M) + i32(a.len)
}
|};
  show "forward comptime const reference"
    {|comptime const A = B
comptime const B = 4
fn main(): i32 {
    var a: [A]u8 = [0, 0, 0, 0]
    return i32(a.len)
}
|};
  show "comptime const cycle"
    {|comptime const A = B + 1
comptime const B = A + 1
fn main(): i32 { return A }
|};
  show "named arguments bind by name in comptime calls"
    {|fn sub(a: i32, b: i32): i32 { return a - b }
comptime const N = sub(b: 8, a: 12)
fn main(): i32 {
    var a: [N]u8 = [0, 0, 0, 0]
    return i32(a.len)
}
|};
  show "string escapes decoded in comptime"
    {|comptime const S = "a\nb\t\\"
comptime const N = S.len
fn main(): i32 {
    var a: [N]u8 = [0, 0, 0, 0, 0]
    return i32(a.len)
}
|};
  show "nested block bindings do not leak in comptime"
    {|fn main(): i32 {
    const N = comptime {
        var x = 4
        if true {
            var x = 99
            x = x + 1
        }
        x
    }
    var a: [N]u8 = [0, 0, 0, 0]
    return i32(a.len)
}
|};
  [%expect
    {|
    local comptime const as comptime arg and array length:
    ok
    local comptime const runtime initializer:
    E0318: comptime const `N` must be known at compile time, but its initializer uses a runtime value. Use literals, other comptime consts, @size_of/@align_of/@offset_of, or a plain `const` for a runtime value
    local plain const visible in comptime:
    ok
    forward comptime const reference:
    ok
    comptime const cycle:
    E0318: comptime const `A` depends on `B`, which is not a known compile-time value. Check for a cycle between comptime consts, or a runtime initializer in `B`
    E0318: comptime const `B` depends on `A`, which is not a known compile-time value. Check for a cycle between comptime consts, or a runtime initializer in `A`
    named arguments bind by name in comptime calls:
    ok
    string escapes decoded in comptime:
    ok
    nested block bindings do not leak in comptime:
    ok
    |}]

let%expect_test "comptime layout intrinsics" =
  show "size align offset of struct enum array"
    {|struct P { x: i64, y: i32 }
enum E { A, B }
comptime const S = @size_of(P)
comptime const A = @align_of(P)
comptime const O = @offset_of(P, y)
comptime const ES = @size_of(E)
comptime const AS = @size_of([4]i32)
fn main(): i32 {
    var a: [S]u8 = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    var b: [A]u8 = [0, 0, 0, 0, 0, 0, 0, 0]
    var c: [O]u8 = [0, 0, 0, 0, 0, 0, 0, 0]
    var d: [ES]u8 = [0, 0, 0, 0]
    var e: [AS]u8 = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    return i32(a.len + b.len + c.len + d.len + e.len)
}
|};
  show "comptime block size_of"
    {|struct P { x: i64, y: i32 }
fn main(): i32 {
    const N = comptime { @size_of(P) }
    var a: [N]u8 = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    return i32(a.len)
}
|};
  [%expect
    {|
    size align offset of struct enum array:
    ok
    comptime block size_of:
    ok
    |}]

let%expect_test "comptime overflow is a compile error" =
  show "typed i32 overflow"
    {|comptime const N: i32 = 2147483647 + 1
fn main(): i32 { return N }
|};
  show "shift too large"
    {|comptime const N = 1 << 100
fn main(): i32 { return i32(N) }
|};
  show "u8 width overflow"
    {|comptime const N = u8(200) + u8(100)
fn main(): i32 { return i32(N) }
|};
  show "u8 wrapping arithmetic wraps at width"
    {|comptime const N = u8(200) +% u8(100)
fn main(): i32 {
    var a: [N]u8 = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    return i32(a.len)
}
|};
  show "division by zero"
    {|comptime const N = 1 / 0
fn main(): i32 { return N }
|};
  show "remainder minimum by -1"
    {|comptime const N: i64 = (-9223372036854775807 - 1) % -1
fn main(): i32 { return i32(N) }
|};
  show "remainder i8 minimum by -1"
    {|comptime const N: i8 = i8(-128) % i8(-1)
fn main(): i32 { return i32(N) }
|};
  [%expect
    {|
    typed i32 overflow:
    E0318: comptime const `N` has value 2147483648, which does not fit in i32. Use a wider type or change the initializer
    shift too large:
    E0318: comptime const `N` cannot be computed at compile time: shift count 100 is out of range at compile time for this integer type
    W0012: redundant cast: this value already has type `i32`, so the cast does nothing; remove it
    u8 width overflow:
    E0318: comptime const `N` cannot be computed at compile time: integer overflow: value 300 does not fit in u8 at compile time
    u8 wrapping arithmetic wraps at width:
    ok
    division by zero:
    E0318: comptime const `N` cannot be computed at compile time: division by zero at compile time
    remainder minimum by -1:
    E0318: comptime const `N` cannot be computed at compile time: integer overflow in compile-time remainder
    remainder i8 minimum by -1:
    E0318: comptime const `N` cannot be computed at compile time: integer overflow in compile-time remainder
    |}]
