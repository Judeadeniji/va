let show label source =
  print_endline (label ^ ":");
  Test_harness.print_hir_errors source

let%expect_test "unsafe isolation" =
  show "deref"
    {|fn bad(p: *i32): i32 { *p }
fn good(p: *i32): i32 { unsafe { *p } }
|};
  show "extern call"
    {|extern "c" fn puts(s: [*:0]u8): i32
fn bad(s: [*:0]u8): i32 { puts(s) }
fn good(s: [*:0]u8): i32 { unsafe { puts(s) } }
|};
  show "mutable global"
    {|var counter: i32 = 0
fn bad(): i32 { counter }
fn good(): i32 { unsafe { counter } }
|};
  show "ptr cast and bytes to str"
    {|fn bad_cast(p: *i32): *u8 { @ptr_cast(p) }
fn good_cast(p: *i32): *u8 { unsafe { @ptr_cast(p) } }
fn bad_str(b: []u8): str { str(b) }
fn good_str(b: []u8): str { unsafe { str(b) } }
|};
  show "asm"
    {|fn bad(): void { asm("nop") }
fn good(): void { unsafe { asm("nop") } }
|};
  [%expect
    {|
    deref:
    E0400: raw pointer dereference requires an unsafe block
    extern call:
    E0400: call to extern function `puts` requires an unsafe block
    mutable global:
    E0400: accessing mutable module global `counter` requires an unsafe block
    ptr cast and bytes to str:
    E0400: @ptr_cast requires an unsafe block
    E0400: unchecked bytes-to-str conversion requires an unsafe block
    asm:
    E0400: asm requires an unsafe block
    |}]

let%expect_test "fmt validation failures" =
  show "arity"
    {|const fmt = @import("fmt")
const io = @import("io")
fn bad(): void | io.IoError { fmt.println("{} {}") }
|};
  show "index"
    {|const fmt = @import("fmt")
const io = @import("io")
fn bad(): void | io.IoError { fmt.println("{2}", [1]) }
|};
  show "named"
    {|const fmt = @import("fmt")
const io = @import("io")
fn bad(): void | io.IoError { fmt.println("{missing}") }
|};
  show "specifier"
    {|const fmt = @import("fmt")
const io = @import("io")
fn bad(): void | io.IoError { fmt.println("{0:d}", ["x"]) }
|};
  show "unused"
    {|const fmt = @import("fmt")
const io = @import("io")
fn bad(): void | io.IoError { fmt.println("{0}", [1, 2]) }
|};
  [%expect
    {|
    arity:
    E0310: fmt template needs at least 2 positional argument(s), got 0
    index:
    E0310: fmt placeholder index 2 out of bounds for 1 argument(s)
    named:
    E0310: fmt named placeholder `{missing}` does not match a local in scope
    specifier:
    E0310: fmt specifier `{0:d}` is not compatible with type str
    unused:
    E0310: fmt call passes 1 unused positional argument(s)
    |}]

let%expect_test "error propagation failures" =
  show "return type"
    {|enum(error) FileError { NotFound }
fn load(): i32 | FileError { FileError.NotFound }
fn bad(): i32 { load()? }
|};
  show "error set"
    {|enum(error) FileError { NotFound }
enum(error) OtherError { Broken }
fn load(): i32 | FileError { FileError.NotFound }
fn bad(): i32 | OtherError { load()? }
|};
  show "non error union"
    {|enum(error) FileError { NotFound }
fn bad(): i32 | FileError {
    const x = 1
    x?
}
|};
  [%expect
    {|
    return type:
    E0311: postfix `?` requires the enclosing function to return an error union T | E
    error set:
    E0311: propagated error set is not contained in the enclosing function's error set
    non error union:
    E0311: postfix `?` on non-error-union type i32
    |}]

let%expect_test "slice mutability and join handle misuse" =
  show "rest slice assignment" {|fn bad(...xs: i32): void {
    xs[0] = 9
}
|};
  show "join arity"
    {|const thread = @import("thread")
fn bad(h: thread.JoinHandle(i32)): i32 | thread.PanicError {
    h.join(1)?
}
|};
  show "join unknown method"
    {|const thread = @import("thread")
fn bad(h: thread.JoinHandle(i32)): void {
    h.unknown()
}
|};
  show "join handle type arity"
    {|const thread = @import("thread")
fn bad(h: thread.JoinHandle(i32, str)): void {}
|};
  show "applied user type" {|fn bad(x: Box(i32)): void {}
|};
  show "str to mutable bytes" {|fn bad(s: str): []u8 { []u8(s) }
|};
  show "immutable slice index write"
    {|fn bad(): i32 {
    const b: []u8 = [1, 2, 3]
    b[0] = 9
    i32(b[0])
}
|};
  show "compound assign immutable"
    {|fn bad(): i32 {
    const x = 1
    x += 2
    x
}
|};
  [%expect
    {|
    rest slice assignment:
    E0307: assignment through an immutable slice is not allowed
    join arity:
    E0302: too many arguments: expected 0, got 1
    join unknown method:
    E0203: type thread.JoinHandle(i32) has no field `unknown`
    join handle type arity:
    E0319: thread.JoinHandle takes exactly one type argument
    applied user type:
    E0321: applied type `Box(...)` is not a builtin parameterized type; user generics do not exist in v0
    str to mutable bytes:
    E0307: cannot convert str to a mutable []u8 slice
    immutable slice index write:
    E0307: index assignment through immutable binding `b` requires a var binding
    compound assign immutable:
    E0307: cannot assign to `x` because it is immutable. Declare it as `var x = ...` if it needs to change
    |}]

let%expect_test "scope and type failures" =
  show "same scope redeclaration"
    {|fn bad(): i32 {
    const x = 1
    const x: i32 = 2
    x
}
|};
  show "immutable assignment"
    {|fn bad(): i32 {
    const x = 1
    x = 2
    x
}
|};
  show "unresolved and unknown field"
    {|struct Point { x: i32 }
fn bad(p: Point): i32 { p.z + missing }
|};
  show "condition and literal range"
    {|fn bad(): i32 {
    if 1 { 2 } else { 3 }
}
fn small(): u8 { 256 }
|};
  show "generics rejected at parse" {|struct Box<T> { value: T }
|};
  [%expect
    {|
    same scope redeclaration:
    E0201: redeclaration of `x` in the same scope
    immutable assignment:
    E0307: cannot assign to `x` because it was declared with `const`. Declare it as `var x = ...` if it needs to change
    unresolved and unknown field:
    E0203: type Point has no field `z`
    E0200: `missing` is not defined here. Check the spelling, or declare it before this point
    condition and literal range:
    E0304: if condition must be bool, found i32
    E0306: integer literal 256 does not fit in u8
    generics rejected at parse:
    E0110: generic types like `Box<T>` are not supported: a struct cannot take type parameters
    |}]

let%expect_test "narrowing invalidation" =
  show "assign in narrowed branch"
    {|enum(error) E { Bad }
fn load(ok: bool): i32 | E { if ok { 7 } else { E.Bad } }
fn bad(): i32 {
    var x: i32 | E = load(true)
    if @is_error(x) { 1 } else { x = load(false)
        x + 1 }
}
|};
  show "valid narrowing"
    {|enum(error) E { Bad }
fn load(ok: bool): i32 | E { if ok { 7 } else { E.Bad } }
fn good(): i32 {
    const x = load(true)
    if @is_error(x) { 1 } else { x + 1 }
}
|};
  show "address of narrowed"
    {|enum(error) E { Bad }
fn load(ok: bool): i32 | E { if ok { 7 } else { E.Bad } }
fn poison(p: *(i32 | E)): void { unsafe { *p = load(false) } }
fn bad(): i32 {
    var x: i32 | E = load(true)
    if @is_error(x) { 1 } else { poison(&x)
        x + 1 }
}
|};
  show "loop back edge"
    {|enum(error) E { Bad }
fn load(ok: bool): i32 | E { if ok { 7 } else { E.Bad } }
fn bad(): i32 {
    var x: i32 | E = load(true)
    var i: i32 = 0
    var out: i32 = 0
    if @is_error(x) { out = 1 } else {
        while i < 2 {
            out = x
            i = i + 1
            x = load(false)
        }
    }
    out
}
|};
  [%expect
    {|
    assign in narrowed branch:
    E0305: arithmetic on (i32 | E) and i32; operands must share a numeric type, no implicit conversion
    valid narrowing:
    ok
    address of narrowed:
    E0305: arithmetic on (i32 | E) and i32; operands must share a numeric type, no implicit conversion
    loop back edge:
    E0300: assignment: expected i32, found (i32 | E). VA does not convert types automatically; convert explicitly, for example `i32(value)`, if that is what you meant
    |}]

let%expect_test "switch guards and compound assignment" =
  show "guarded arm not exhaustive"
    {|enum Color { Red, Green }
fn f(c: Color, flag: bool): i32 {
    switch c {
        case Color.Red if flag { 1 }
        case Color.Green { 2 }
    }
}
|};
  show "guard plus catchall ok"
    {|enum Color { Red, Green }
fn f(c: Color, flag: bool): i32 {
    switch c {
        case Color.Red if flag { 1 }
        case _ { 2 }
    }
}
|};
  show "bool guarded arm"
    {|fn f(b: bool, flag: bool): i32 {
    switch b {
        case true if flag { 1 }
        case false { 2 }
    }
}
|};
  show "compound assign str"
    {|fn f(): i32 {
    var x: i32 = 1
    x += "a"
    x
}
|};
  show "bracket tuple default"
    {|fn f(): i32 {
    const x = [1, "a"]
    const y = [7]
    x.0 + y.0
}
|};
  show "str to mutable slice" {|fn f(s: str): []u8 { s }
|};
  [%expect
    {|
    guarded arm not exhaustive:
    E0316: non-exhaustive switch over Color: missing Red
    guard plus catchall ok:
    ok
    bool guarded arm:
    E0316: non-exhaustive switch over bool
    compound assign str:
    E0300: compound assignment: expected i32, found str. VA does not convert types automatically; convert explicitly, for example `i32(value)`, if that is what you meant
    bracket tuple default:
    ok
    str to mutable slice:
    E0300: function body: expected []u8, found str. VA does not convert types automatically; convert explicitly, for example `[]u8(value)`, if that is what you meant
    |}]

let%expect_test "record order and literal union switch" =
  show "record field order identity"
    {|fn f(): i32 {
    const r = {b: 2, a: 1}
    const s: {a: i32, b: i32} = r
    s.a * 10 + s.b
}
|};
  show "literal union exhaustive"
    {|fn f(x: 1 | 2): i32 { switch x { case 1 { 10 } case 2 { 20 } } }
|};
  show "literal union missing"
    {|fn f(x: 1 | 2): i32 { switch x { case 1 { 10 } } }
|};
  [%expect
    {|
    record field order identity:
    ok
    literal union exhaustive:
    ok
    literal union missing:
    E0316: non-exhaustive switch over literal union: missing 2
    |}]

let%expect_test "comptime breadth" =
  show "comptime string const"
    {|comptime const S = "hello"
fn f(): usize { S.len }
|};
  show "comptime array and record"
    {|struct P { x: i32, y: i32 }
comptime const Q = P { x: 3, y: 4 }
comptime const XS = [10, 20, 30]
fn f(): i32 { Q.x + XS[1] }
|};
  show "comptime param non-const arg"
    {|fn f(comptime n: i32): i32 { n + 1 }
fn g(): i32 { var x: i32 = 5
    f(x) }
|};
  show "compiler version"
    {|const builtin = @import("builtin")
fn f(): usize { builtin.compiler_version.len }
|};
  [%expect
    {|
    comptime string const:
    ok
    comptime array and record:
    ok
    comptime param non-const arg:
    E0318: argument for comptime parameter `n` must be compile-time evaluable
    compiler version:
    ok
    |}]

let%expect_test "bare assignment is reassignment only" =
  show "undeclared" {|fn bad(): i32 {
    x = 2
    x
}
|};
  show "const reassignment"
    {|fn bad(): i32 {
    const x = 2
    x = 3
    x
}
|};
  show "comptime const reassignment"
    {|fn bad(): i32 {
    comptime const x = 2
    x = 3
    x
}
|};
  show "var reassignment ok"
    {|fn good(): i32 {
    var x = 2
    x = 3
    x
}
|};
  show "pattern reassignment ok"
    {|fn pair(): [i32, i32] { [3, 2] }
fn good(): i32 {
    var x = 2
    var y = 3
    [x, y] = pair()
    x * 10 + y
}
|};
  show "pattern undeclared"
    {|fn pair(): [i32, i32] { [3, 2] }
fn bad(): i32 {
    [x, y] = pair()
    x + y
}
|};
  [%expect
    {|
    undeclared:
    E0307: `x` has not been declared. Write `const x = ...` for a value that never changes, or `var x = ...` if it changes
    const reassignment:
    E0307: cannot assign to `x` because it was declared with `const`. Declare it as `var x = ...` if it needs to change
    comptime const reassignment:
    E0307: cannot assign to `x` because it was declared with `comptime const`. Declare it as `var x = ...` if it needs to change
    var reassignment ok:
    ok
    pattern reassignment ok:
    ok
    pattern undeclared:
    E0307: `x` has not been declared. Write `const x = ...` for a value that never changes, or `var x = ...` if it changes; a bare pattern only reassigns existing `var` names
    E0307: `y` has not been declared. Write `const y = ...` for a value that never changes, or `var y = ...` if it changes; a bare pattern only reassigns existing `var` names
    |}]
