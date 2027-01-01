let show label source =
  print_endline (label ^ ":");
  Test_harness.print_hir_errors source

let show_mir label source =
  print_endline (label ^ ":");
  Test_harness.print_mir_errors source

let%expect_test "generic functions" =
  show "max two instantiations"
    {|fn max(T: type, a: T, b: T): T {
    if a > b { return a }
    return b
}
fn main(): i32 {
    const x = max(i32, 40, 2)
    const y = max(f64, 1.5, 2.5)
    if y > 2.0 { return x }
    return 0
}
|};
  show "comptime keyword rejected"
    {|fn max(comptime T: type, a: T, b: T): T { return a }
fn main(): i32 { return max(i32, 40, 2) }
|};
  show "bad instantiation names itself"
    {|fn add(T: type, a: T, b: T): T { return a + b }
fn main(): i32 { return add(str, "a", "b") }
|};
  show "missing type argument"
    {|fn max(T: type, a: T, b: T): T { return a }
fn main(): i32 { return max(40, 2) }
|};
  [%expect
    {|
    max two instantiations:
    ok
    comptime keyword rejected:
    E0322: `comptime T: type` does not need the `comptime` keyword: a `type` is always known at compile time. Write `T: type` instead
    bad instantiation names itself:
    E0305: arithmetic on str and str; operands must share a numeric type, no implicit conversion (in instantiation `add(str)`)
    E0300: return value: expected i32, found str. These are different types and VA does not convert between them automatically
    missing type argument:
    E0322: the argument for type parameter `T` of `max` must be a type known at compile time, for example `max(i32, ...)`
    |}]

let%expect_test "type returning functions" =
  show "list identity and methods"
    {|fn List(T: type): type {
    return struct { items: []T, len: usize }
}
const IntList = List(i32)
fn total(T: type, self: List(T)): usize { return self.len }
fn take(xs: IntList): usize { return xs.total() }
fn main(): i32 {
    const xs: List(i32) = { items: [40, 2], len: 2 }
    const ys = IntList { items: [1], len: 1 }
    if take(xs) + take(ys) == 3 { return 42 }
    return 0
}
|};
  show "different instantiation different type"
    {|fn List(T: type): type {
    return struct { items: []T, len: usize }
}
const IntList = List(i32)
const StrList = List(str)
fn take(xs: IntList): usize { return xs.len }
fn main(): i32 {
    const ys = StrList { items: ["a"], len: 1 }
    if take(ys) == 1 { return 42 }
    return 0
}
|};
  show "runtime parameter in type function"
    {|fn Bad(T: type, n: i32): type { return T }
fn main(): i32 { return 0 }
|};
  [%expect
    {|
    list identity and methods:
    ok
    different instantiation different type:
    E0303: argument type mismatch: expected List(i32), found List(str)
    runtime parameter in type function:
    E0322: type function `Bad` returns `type`, so parameter `n` must also be a type parameter (`n: type`): a type cannot depend on a runtime value
    |}]

let%expect_test "comptime values materialize" =
  show "aggregate and string constants"
    {|struct Cfg { size: usize, name: str, items: []i32 }
fn make_config(T: type): Cfg {
    return Cfg { size: @size_of(T), name: "cfg", items: [40, 2] }
}
fn greeting(): str { return "hello" }
const cfg = make_config(i64)
const s = greeting()
fn main(): i32 {
    if cfg.size == 8 && s == "hello" { return cfg.items[0] + cfg.items[1] }
    return 0
}
|};
  show "pointer in comptime value rejected"
    {|fn boxed(T: type): *T { return @ptr_cast(0) }
const p = boxed(i32)
fn main(): i32 { return 0 }
|};
  [%expect
    {|
    aggregate and string constants:
    ok
    pointer in comptime value rejected:
    E0400: @ptr_cast requires an unsafe block (in instantiation `boxed(i32)`)
    E0322: a compile-time value cannot contain a pointer: the pointer would point into compile-time memory that does not exist at runtime. Return the value itself, a slice, or a string instead
    |}]

let%expect_test "union narrowing" =
  show "switch and is"
    {|fn describe(x: i32 | str): i32 {
    switch x {
        case i32 { return x }
        case str => |s| { return 7 }
    }
}
fn pick(x: i32 | str): i32 {
    if x is i32 { return x }
    return 7
}
fn main(): i32 { return describe(35) + pick("hi") }
|};
  show "non exhaustive"
    {|fn f(x: i32 | str): i32 {
    switch x {
        case i32 { return x }
    }
}
fn main(): i32 { return f(1) }
|};
  show "duplicate arm"
    {|fn f(x: i32 | str): i32 {
    switch x {
        case i32 { return x }
        case i32 { return 1 }
        case str { return 7 }
    }
}
fn main(): i32 { return f(1) }
|};
  show "is non member"
    {|fn f(x: i32 | str): bool { return x is bool }
fn main(): i32 { return 0 }
|};
  show "generic switch"
    {|fn pick(T: type, x: T | str): i32 {
    switch x {
        case T => |v| { return 35 }
        case str { return 7 }
    }
}
fn main(): i32 { return pick(i32, 1) + pick(i32, "hi") }
|};
  [%expect
    {|
    switch and is:
    ok
    non exhaustive:
    E0316: non-exhaustive switch over (i32 | str): missing `case str`, or add an `else` arm
    duplicate arm:
    E0316: duplicate switch arm for type `i32`
    is non member:
    E0305: `is bool` does not apply to (i32 | str). The `is` test names one member of a union, for example `x is            i32` when `x` has type `i32 | str`
    generic switch:
    ok
    |}]

let%expect_test "union flow and escape" =
  show_mir "narrowed join consumed"
    {|const thread = @import("thread")
fn f(x: thread.JoinHandle(i32) | i32): i32 {
    switch x {
        case thread.JoinHandle(i32) => |h| {
            h.detach()
            return 42
        }
        case i32 { return x }
    }
}
fn main(): i32 { return f(thread.spawn(fn(): i32 { return 42 })) }
|};
  show_mir "dropped handle in union"
    {|const thread = @import("thread")
fn main(): i32 {
    var x: thread.JoinHandle(i32) | i32 = thread.spawn(fn(): i32 { return 42 })
    return 0
}
|};
  show_mir "slice member escape"
    {|fn f(): []i32 | i32 {
    var xs = [40, 2]
    return xs
}
fn main(): i32 {
    switch f() {
        case []i32 => |ys| { return ys[0] }
        case i32 { return 0 }
    }
}
|};
  [%expect
    {|
    narrowed join consumed:
    ok
    dropped handle in union:
    E0501: `x` is never finished on the exit path. Finish this (thread.JoinHandle(i32) | i32) exactly once using one of: `join(self: thread.JoinHandle(T)): T | thread.PanicError`; `detach(self: thread.JoinHandle(T)): void`, or transfer it to the caller by returning it
    slice member escape:
    E0510: `slice.tmp` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    |}]
