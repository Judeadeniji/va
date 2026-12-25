open Va_base
open Test_lexer_syntax_support

let%expect_test "unit: primitive types" =
  print_kinds
    {|fn primitives(a: i8, b: i16, c: i32, d: i64, e: u8, f: u16, g: u32, h: u64, i: usize, j: isize, k: f32, l: f64, m: bool, n: char, o: str, p: cstr): void
|};
  [%expect
    {|
    fn("fn") ident("primitives") (("(") ident("a") :(":") ident("i8") ,(",") ident("b") :(":") ident("i16") ,(",")
    ident("c") :(":") ident("i32") ,(",") ident("d") :(":") ident("i64") ,(",") ident("e") :(":") ident("u8") ,(",")
    ident("f") :(":") ident("u16") ,(",") ident("g") :(":") ident("u32") ,(",") ident("h") :(":") ident("u64") ,(",")
    ident("i") :(":") ident("usize") ,(",") ident("j") :(":") ident("isize") ,(",") ident("k") :(":") ident("f32") ,(",")
    ident("l") :(":") ident("f64") ,(",") ident("m") :(":") ident("bool") ,(",") ident("n") :(":") ident("char") ,(",")
    ident("o") :(":") ident("str") ,(",") ident("p") :(":") ident("cstr") )(")") :(":") ident("void") newline("\n") eof("")
    |}]

let%expect_test "unit: pointer and sequence types" =
  print_kinds
    {|fn sequences(p: *T, mp: [*]T, sl: []T, arr: [16]u8, cstr: [*:0]u8, opaque: *anyopaque): void
|};
  [%expect
    {|
    fn("fn") ident("sequences") (("(") ident("p") :(":") *("*") ident("T") ,(",") ident("mp") :(":") [("[") *("*") ]("]")
    ident("T") ,(",") ident("sl") :(":") [("[") ]("]") ident("T") ,(",") ident("arr") :(":") [("[") int("16") ]("]")
    ident("u8") ,(",") ident("cstr") :(":") [("[") *("*") :(":") int("0") ]("]") ident("u8") ,(",") ident("opaque") :(":")
    *("*") ident("anyopaque") )(")") :(":") ident("void") newline("\n") eof("")
    |}]

let%expect_test "unit: optional pointer and optional collection types" =
  print_kinds
    {|type MaybePtr = ?*Point
type MaybeMany = ?[*]u8
type MaybeSlice = ?[]u8
type MaybeStr = ?str
type MaybeError = ?error
|};
  [%expect
    {|
    type("type") ident("MaybePtr") =("=") ?("?") *("*") ident("Point") newline("\n") type("type") ident("MaybeMany") =("=")
    ?("?") [("[") *("*") ]("]") ident("u8") newline("\n") type("type") ident("MaybeSlice") =("=") ?("?") [("[") ]("]")
    ident("u8") newline("\n") type("type") ident("MaybeStr") =("=") ?("?") ident("str") newline("\n") type("type")
    ident("MaybeError") =("=") ?("?") error("error") newline("\n") eof("")
    |}]

let%expect_test "unit: union types" =
  print_kinds
    {|type Color = "red" | "green" | "blue"
type MaybeCount = u32 | null
type LiteralMix = 1 | 2 | true | "auto"
type Open = i32 | error
type Closed = i32 | ParseError
|};
  [%expect
    {|
    type("type") ident("Color") =("=") string("\"red\"") |("|") string("\"green\"") |("|") string("\"blue\"") newline("\n")
    type("type") ident("MaybeCount") =("=") ident("u32") |("|") null("null") newline("\n") type("type") ident("LiteralMix")
    =("=") int("1") |("|") int("2") |("|") true("true") |("|") string("\"auto\"") newline("\n") type("type") ident("Open")
    =("=") ident("i32") |("|") error("error") newline("\n") type("type") ident("Closed") =("=") ident("i32") |("|")
    ident("ParseError") newline("\n") eof("")
    |}]

let%expect_test "unit: literal types" =
  print_kinds {|type Red = "red"
type Answer = 42
type Enabled = true
|};
  [%expect
    {|
    type("type") ident("Red") =("=") string("\"red\"") newline("\n") type("type") ident("Answer") =("=") int("42")
    newline("\n") type("type") ident("Enabled") =("=") true("true") newline("\n") eof("")
    |}]

let%expect_test "unit: error collection types" =
  print_kinds
    {|type ErrorSlice = []error
type ErrorMap = { last: error, count: u32 }
|};
  [%expect
    {|
    type("type") ident("ErrorSlice") =("=") [("[") ]("]") error("error") newline("\n") type("type") ident("ErrorMap") =("=")
    {("{") ident("last") :(":") error("error") ,(",") ident("count") :(":") ident("u32") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: tuple types" =
  print_kinds
    {|type Pair = [i32, str]
type Triple = [i32, str, bool]
fn tuple_return() -> (i32, str) {
    [1, "one"]
}
fn union_return() -> (i32 | str) {
    1
}
|};
  [%expect
    {|
    type("type") ident("Pair") =("=") [("[") ident("i32") ,(",") ident("str") ]("]") newline("\n") type("type")
    ident("Triple") =("=") [("[") ident("i32") ,(",") ident("str") ,(",") ident("bool") ]("]") newline("\n") fn("fn")
    ident("tuple_return") (("(") )(")") ->("->") (("(") ident("i32") ,(",") ident("str") )(")") {("{") newline("\n") [("[")
    int("1") ,(",") string("\"one\"") ]("]") newline("\n") }("}") newline("\n") fn("fn") ident("union_return") (("(") )(")")
    ->("->") (("(") ident("i32") |("|") ident("str") )(")") {("{") newline("\n") int("1") newline("\n") }("}") newline("\n")
    eof("")
    |}]

let%expect_test "unit: anonymous record types" =
  print_kinds
    {|type Point = { x: f64, y: f64 }
fn area(r: { w: f64, h: f64 }): f64 {
    return r.w * r.h
}
type Nested = { inner: { x: i32, y: i32 }, label: str }
|};
  [%expect
    {|
    type("type") ident("Point") =("=") {("{") ident("x") :(":") ident("f64") ,(",") ident("y") :(":") ident("f64") }("}")
    newline("\n") fn("fn") ident("area") (("(") ident("r") :(":") {("{") ident("w") :(":") ident("f64") ,(",") ident("h")
    :(":") ident("f64") }("}") )(")") :(":") ident("f64") {("{") newline("\n") return("return") ident("r") .(".") ident("w")
    *("*") ident("r") .(".") ident("h") newline("\n") }("}") newline("\n") type("type") ident("Nested") =("=") {("{")
    ident("inner") :(":") {("{") ident("x") :(":") ident("i32") ,(",") ident("y") :(":") ident("i32") }("}") ,(",")
    ident("label") :(":") ident("str") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: function types" =
  print_kinds
    {|type Callback = fn(self: *Writer, bytes: []u8) -> usize | error
type ColonCallback = fn(self: *Writer, bytes: []u8): usize | error
type Thunk = fn() -> void
type RestFn = fn(...values: []i32) -> i32
type VariadicExtern = fn(format: [*:0]u8, ...): i32
type AllocCallback = fn[alloc](x: i32) -> i32
|};
  [%expect
    {|
    type("type") ident("Callback") =("=") fn("fn") (("(") ident("self") :(":") *("*") ident("Writer") ,(",") ident("bytes")
    :(":") [("[") ]("]") ident("u8") )(")") ->("->") ident("usize") |("|") error("error") newline("\n") type("type")
    ident("ColonCallback") =("=") fn("fn") (("(") ident("self") :(":") *("*") ident("Writer") ,(",") ident("bytes") :(":")
    [("[") ]("]") ident("u8") )(")") :(":") ident("usize") |("|") error("error") newline("\n") type("type") ident("Thunk")
    =("=") fn("fn") (("(") )(")") ->("->") ident("void") newline("\n") type("type") ident("RestFn") =("=") fn("fn") (("(")
    ...("...") ident("values") :(":") [("[") ]("]") ident("i32") )(")") ->("->") ident("i32") newline("\n") type("type")
    ident("VariadicExtern") =("=") fn("fn") (("(") ident("format") :(":") [("[") *("*") :(":") int("0") ]("]") ident("u8")
    ,(",") ...("...") )(")") :(":") ident("i32") newline("\n") type("type") ident("AllocCallback") =("=") fn("fn") [("[")
    ident("alloc") ]("]") (("(") ident("x") :(":") ident("i32") )(")") ->("->") ident("i32") newline("\n") eof("")
    |}]

let%expect_test "unit: qualified and built-in parameterized types" =
  print_kinds
    {|type Handle = thread.JoinHandle(i32)
type Alloc = mem.Allocator
type Reader = io.Reader
type Writer = io.Writer
type Bytes = collections.Bytes
type HandleResult = thread.JoinHandle(i32) | error
|};
  [%expect
    {|
    type("type") ident("Handle") =("=") ident("thread") .(".") ident("JoinHandle") (("(") ident("i32") )(")") newline("\n")
    type("type") ident("Alloc") =("=") ident("mem") .(".") ident("Allocator") newline("\n") type("type") ident("Reader")
    =("=") ident("io") .(".") ident("Reader") newline("\n") type("type") ident("Writer") =("=") ident("io") .(".")
    ident("Writer") newline("\n") type("type") ident("Bytes") =("=") ident("collections") .(".") ident("Bytes")
    newline("\n") type("type") ident("HandleResult") =("=") ident("thread") .(".") ident("JoinHandle") (("(") ident("i32")
    )(")") |("|") error("error") newline("\n") eof("")
    |}]

let%expect_test "unit: array length type expression" =
  print_kinds
    {|type Empty = [0]u8
type Named = [N]u8
type Computed = [LEN + 1]u8
type Matrix = [[4]f64]
|};
  [%expect
    {|
    type("type") ident("Empty") =("=") [("[") int("0") ]("]") ident("u8") newline("\n") type("type") ident("Named") =("=")
    [("[") ident("N") ]("]") ident("u8") newline("\n") type("type") ident("Computed") =("=") [("[") ident("LEN") +("+")
    int("1") ]("]") ident("u8") newline("\n") type("type") ident("Matrix") =("=") [("[") [("[") int("4") ]("]") ident("f64")
    ]("]") newline("\n") eof("")
    |}]

let%expect_test "unit: never type" =
  print_kinds
    {|fn fail() -> never {
    unreachable
}
type Diverges = fn() -> never
|};
  [%expect
    {|
    fn("fn") ident("fail") (("(") )(")") ->("->") ident("never") {("{") newline("\n") ident("unreachable") newline("\n")
    }("}") newline("\n") type("type") ident("Diverges") =("=") fn("fn") (("(") )(")") ->("->") ident("never") newline("\n")
    eof("")
    |}]
