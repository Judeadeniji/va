let show label source =
  print_endline (label ^ ":");
  Test_harness.print_hir_errors source

let%expect_test "unsafe isolation" =
  show "deref"
    {|fn bad(p: *i32): i32 { return *p }
fn good(p: *i32): i32 { return unsafe { *p } }
|};
  show "extern call"
    {|extern "c" fn puts(s: [*:0]u8): i32
fn bad(s: [*:0]u8): i32 { return puts(s) }
fn good(s: [*:0]u8): i32 { return unsafe { puts(s) } }
|};
  show "mutable global"
    {|var counter: i32 = 0
fn bad(): i32 { return counter }
fn good(): i32 { return unsafe { counter } }
|};
  show "ptr cast and bytes to str"
    {|fn bad_cast(p: *i32): *u8 { return @ptr_cast(p) }
fn good_cast(p: *i32): *u8 { return unsafe { @ptr_cast(p) } }
fn bad_str(b: []u8): str { return str(b) }
fn good_str(b: []u8): str { return unsafe { str(b) } }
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
fn bad(): void | io.IoError { return fmt.println("{} {}") }
|};
  show "index"
    {|const fmt = @import("fmt")
const io = @import("io")
fn bad(): void | io.IoError { return fmt.println("{2}", [1]) }
|};
  show "named"
    {|const fmt = @import("fmt")
const io = @import("io")
fn bad(): void | io.IoError { return fmt.println("{missing}") }
|};
  show "specifier"
    {|const fmt = @import("fmt")
const io = @import("io")
fn bad(): void | io.IoError { return fmt.println("{0:d}", ["x"]) }
|};
  show "unused"
    {|const fmt = @import("fmt")
const io = @import("io")
fn bad(): void | io.IoError { return fmt.println("{0}", [1, 2]) }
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
fn load(): i32 | FileError { return FileError.NotFound }
fn bad(): i32 { return load()? }
|};
  show "error set"
    {|enum(error) FileError { NotFound }
enum(error) OtherError { Broken }
fn load(): i32 | FileError { return FileError.NotFound }
fn bad(): i32 | OtherError { return load()? }
|};
  show "non error union"
    {|enum(error) FileError { NotFound }
fn bad(): i32 | FileError {
    const x = 1
    return x?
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
    return h.join(1)?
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
  show "str to mutable bytes" {|fn bad(s: str): []u8 { return []u8(s) }
|};
  show "immutable slice index write"
    {|fn bad(): i32 {
    const b: []u8 = [1, 2, 3]
    b[0] = 9
    return i32(b[0])
}
|};
  show "compound assign immutable"
    {|fn bad(): i32 {
    const x = 1
    x += 2
    return x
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
    E0322: applied type `Box(...)` is not defined here. Define a type function first, for example `fn Box(T: type): type`, or use a concrete type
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
    return x
}
|};
  show "immutable assignment"
    {|fn bad(): i32 {
    const x = 1
    x = 2
    return x
}
|};
  show "unresolved and unknown field"
    {|struct Point { x: i32 }
fn bad(p: Point): i32 { return p.z + missing }
|};
  show "condition and literal range"
    {|fn bad(): i32 {
    return if 1 { 2 } else { 3 }
}
fn small(): u8 { return 256 }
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
fn load(ok: bool): i32 | E { return if ok { 7 } else { E.Bad } }
fn bad(): i32 {
    var x: i32 | E = load(true)
    return if @is_error(x) { 1 } else { x = load(false)
        x + 1 }
}
|};
  show "valid narrowing"
    {|enum(error) E { Bad }
fn load(ok: bool): i32 | E { return if ok { 7 } else { E.Bad } }
fn good(): i32 {
    const x = load(true)
    return if @is_error(x) { 1 } else { x + 1 }
}
|};
  show "address of narrowed"
    {|enum(error) E { Bad }
fn load(ok: bool): i32 | E { return if ok { 7 } else { E.Bad } }
fn poison(p: *(i32 | E)): void { unsafe { *p = load(false) } }
fn bad(): i32 {
    var x: i32 | E = load(true)
    return if @is_error(x) { 1 } else { poison(&x)
        x + 1 }
}
|};
  show "loop back edge"
    {|enum(error) E { Bad }
fn load(ok: bool): i32 | E { return if ok { 7 } else { E.Bad } }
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
    return out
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
    E0300: assignment: expected i32, found (i32 | E). These are different types and VA does not convert between them automatically
    |}]

let%expect_test "switch guards and compound assignment" =
  show "guarded arm not exhaustive"
    {|enum Color { Red, Green }
fn f(c: Color, flag: bool): i32 {
    return switch c {
        case Color.Red if flag { 1 }
        case Color.Green { 2 }
    }
}
|};
  show "guard plus catchall ok"
    {|enum Color { Red, Green }
fn f(c: Color, flag: bool): i32 {
    return switch c {
        case Color.Red if flag { 1 }
        case _ { 2 }
    }
}
|};
  show "bool guarded arm"
    {|fn f(b: bool, flag: bool): i32 {
    return switch b {
        case true if flag { 1 }
        case false { 2 }
    }
}
|};
  show "compound assign str"
    {|fn f(): i32 {
    var x: i32 = 1
    x += "a"
    return x
}
|};
  show "bracket tuple default"
    {|fn f(): i32 {
    const x = [1, "a"]
    const y = [7]
    return x.0 + y.0
}
|};
  show "str to mutable slice" {|fn f(s: str): []u8 { return s }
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
    E0300: compound assignment: expected i32, found str. These are different types and VA does not convert between them automatically
    bracket tuple default:
    ok
    str to mutable slice:
    E0300: return value: expected []u8, found str. These are different types and VA does not convert between them automatically
    |}]

let%expect_test "record order and literal union switch" =
  show "record field order identity"
    {|fn f(): i32 {
    const r = {b: 2, a: 1}
    const s: {a: i32, b: i32} = r
    return s.a * 10 + s.b
}
|};
  show "literal union exhaustive"
    {|fn f(x: 1 | 2): i32 { return switch x { case 1 { 10 } case 2 { 20 } } }
|};
  show "literal union missing"
    {|fn f(x: 1 | 2): i32 { return switch x { case 1 { 10 } } }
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
fn f(): usize { return S.len }
|};
  show "comptime array and record"
    {|struct P { x: i32, y: i32 }
comptime const Q = P { x: 3, y: 4 }
comptime const XS = [10, 20, 30]
fn f(): i32 { return Q.x + XS[1] }
|};
  show "comptime param non-const arg"
    {|fn f(comptime n: i32): i32 { return n + 1 }
fn g(): i32 { var x: i32 = 5
    return f(x) }
|};
  show "compiler version"
    {|const builtin = @import("builtin")
fn f(): usize { return builtin.compiler_version.len }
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
    return x
}
|};
  show "const reassignment"
    {|fn bad(): i32 {
    const x = 2
    x = 3
    return x
}
|};
  show "comptime const reassignment"
    {|fn bad(): i32 {
    comptime const x = 2
    x = 3
    return x
}
|};
  show "var reassignment ok"
    {|fn good(): i32 {
    var x = 2
    x = 3
    return x
}
|};
  show "pattern reassignment ok"
    {|fn pair(): [i32, i32] { return [3, 2] }
fn good(): i32 {
    var x = 2
    var y = 3
    [x, y] = pair()
    return x * 10 + y
}
|};
  show "pattern undeclared"
    {|fn pair(): [i32, i32] { return [3, 2] }
fn bad(): i32 {
    [x, y] = pair()
    return x + y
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

let%expect_test "unimported standard library packages do not resolve" =
  List.iter
    (fun pkg -> show pkg ("fn main(): i32 { return " ^ pkg ^ ".whatever }\n"))
    [
      "builtin";
      "mem";
      "heap";
      "collections";
      "string";
      "fmt";
      "io";
      "fs";
      "math";
      "os";
      "process";
      "time";
      "thread";
      "sync";
      "backdrop";
      "testing";
      "debug";
      "sys";
    ];
  show "type position" {|fn main(): void | io.IoError { return }
|};
  show "applied type position"
    {|fn f(x: thread.JoinHandle(i32)): i32 { return 0 }
|};
  show "pattern position"
    {|fn f(x: i32): i32 {
    return switch x {
        case builtin.Os.linux { 1 }
        else { 0 }
    }
}
|};
  show "record literal position"
    {|fn main(): i32 {
    const r = io.Reader { ctx: null }
    return 0
}
|};
  show "alias does not unlock bare name"
    {|const f = @import("fmt")
fn main(): i32 {
    fmt.println("hi")
    return 0
}
|};
  show "imported alias resolves"
    {|const f = @import("fmt")
const i = @import("io")
fn main(): void | i.IoError {
    f.println("hi")?
    return
}
|};
  show "variant_of needs an enum" {|fn f(): str { return @variant_of(42) }
|};
  show "variant_of arity"
    {|enum Color { Red, Green }
fn f(): str { return @variant_of() }
|};
  show "name_of arity" {|fn f(): str { return @name_of() }
|};
  show "name_of literal" {|fn f(): str { return @name_of(42) }
|};
  show "name_of missing field"
    {|struct Point { pub x: i32 }
fn f(): str { return @name_of(Point.z) }
|};
  show "name_of unknown" {|fn f(): str { return @name_of(missing_name) }
|};
  show "name_of import" {|fn f(): str { return @name_of(@import("fmt")) }
|};
  show "name_of anonymous type" {|fn f(): str { return @name_of([]i32) }
|};
  show "name_of call"
    {|fn side(): i32 { return 1 }
fn f(): str { return @name_of(side()) }
|};
  [%expect
    {|
    builtin:
    E0200: `builtin` is not defined here. Import it first: `const builtin = @import("builtin")`
    mem:
    E0200: `mem` is not defined here. Import it first: `const mem = @import("mem")`
    heap:
    E0200: `heap` is not defined here. Import it first: `const heap = @import("heap")`
    collections:
    E0200: `collections` is not defined here. Import it first: `const collections = @import("collections")`
    string:
    E0200: `string` is not defined here. Import it first: `const string = @import("string")`
    fmt:
    E0200: `fmt` is not defined here. Import it first: `const fmt = @import("fmt")`
    io:
    E0200: `io` is not defined here. Import it first: `const io = @import("io")`
    fs:
    E0200: `fs` is not defined here. Import it first: `const fs = @import("fs")`
    math:
    E0200: `math` is not defined here. Import it first: `const math = @import("math")`
    os:
    E0200: `os` is not defined here. Import it first: `const os = @import("os")`
    process:
    E0200: `process` is not defined here. Import it first: `const process = @import("process")`
    time:
    E0200: `time` is not defined here. Import it first: `const time = @import("time")`
    thread:
    E0200: `thread` is not defined here. Import it first: `const thread = @import("thread")`
    sync:
    E0200: `sync` is not defined here. Import it first: `const sync = @import("sync")`
    backdrop:
    E0200: `backdrop` is not defined here. Import it first: `const backdrop = @import("backdrop")`
    testing:
    E0200: `testing` is not defined here. Import it first: `const testing = @import("testing")`
    debug:
    E0200: `debug` is not defined here. Import it first: `const debug = @import("debug")`
    sys:
    E0200: `sys` is not defined here. Import it first: `const sys = @import("sys")`
    type position:
    E0200: `io` is not defined here. Import it first: `const io = @import("io")`
    applied type position:
    E0200: `thread` is not defined here. Import it first: `const thread = @import("thread")`
    pattern position:
    E0200: `builtin` is not defined here. Import it first: `const builtin = @import("builtin")`
    record literal position:
    E0200: `io` is not defined here. Import it first: `const io = @import("io")`
    alias does not unlock bare name:
    E0200: `fmt` is not defined here. Import it first: `const fmt = @import("fmt")`
    E0200: `fmt` is not defined here. Import it first: `const fmt = @import("fmt")`
    imported alias resolves:
    ok
    variant_of needs an enum:
    E0318: @variant_of takes an enum value and returns its variant name as a str, for example `@variant_of(color)`. Got i32
    variant_of arity:
    E0318: @variant_of takes 1 argument(s), got 0
    name_of arity:
    E0318: @name_of takes 1 argument(s), got 0
    name_of literal:
    E0318: @name_of takes a declaration name, not a literal. For example `@name_of(Point)`, `@name_of(Point.x)`, or `@name_of(count)`
    name_of missing field:
    E0203: type Point has no field, variant, or method `z`. Check the spelling against the declaration
    name_of unknown:
    E0200: `missing_name` is not defined here. Check the spelling, or declare it before this point
    name_of import:
    E0318: @name_of takes a declaration name. Bind the import first, for example `const fmt = @import("fmt")`, then write `@name_of(fmt)`
    name_of anonymous type:
    E0318: @name_of takes a named declaration, and that type has no name. Bind it first, for example `type Handler = fn(x: i32): i32`, then write `@name_of(Handler)`
    name_of call:
    E0318: @name_of does not call its operand. Write the declaration name without parentheses, for example `@name_of(side)`. The one call form it accepts is a generic type, for example `@name_of(List(i32))` where `List` is a type function returning `type`
    |}]
