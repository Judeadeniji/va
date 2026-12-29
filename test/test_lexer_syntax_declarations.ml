open Va_base
open Test_lexer_syntax_support

let%expect_test "unit: immutable binding with annotation" =
  print_kinds "name: i32 = 42";
  [%expect {| ident("name") :(":") ident("i32") =("=") int("42") eof("") |}]

let%expect_test "unit: const binding forms" =
  print_kinds {|const count: u32 = 0
const inferred = 42
|};
  [%expect
    {|
    const("const") ident("count") :(":") ident("u32") =("=") int("0") newline("\n") const("const") ident("inferred") =("=")
    int("42") newline("\n") eof("")
    |}]

let%expect_test "unit: mutable binding forms" =
  print_kinds {|var total: i32 = 0
var inferred = 1
var zeroed: u32
|};
  [%expect
    {|
    var("var") ident("total") :(":") ident("i32") =("=") int("0") newline("\n") var("var") ident("inferred") =("=") int("1")
    newline("\n") var("var") ident("zeroed") :(":") ident("u32") newline("\n") eof("")
    |}]

let%expect_test "unit: comptime const declaration" =
  print_kinds
    {|comptime const LIMIT: i32 = 100
comptime const DEFAULT_NAME = "va"
|};
  [%expect
    {|
    comptime("comptime") const("const") ident("LIMIT") :(":") ident("i32") =("=") int("100") newline("\n")
    comptime("comptime") const("const") ident("DEFAULT_NAME") =("=") string("\"va\"") newline("\n") eof("")
    |}]

let%expect_test "unit: destructuring function parameters" =
  print_kinds
    {|fn pair_sum([a, b]: [i32, str]): i32 {
    return a
}
fn point_sum(Point { x, y }: Point): f64 {
    return x + y
}
|};
  [%expect
    {|
    fn("fn") ident("pair_sum") (("(") [("[") ident("a") ,(",") ident("b") ]("]") :(":") [("[") ident("i32") ,(",")
    ident("str") ]("]") )(")") :(":") ident("i32") {("{") newline("\n") return("return") ident("a") newline("\n") }("}")
    newline("\n") fn("fn") ident("point_sum") (("(") ident("Point") {("{") ident("x") ,(",") ident("y") }("}") :(":")
    ident("Point") )(")") :(":") ident("f64") {("{") newline("\n") return("return") ident("x") +("+") ident("y")
    newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: destructuring bindings" =
  print_kinds
    {|const [a, b] = pair
const Point { x, y } = p
var [c, d] = pair
var Point { x, y } = p
|};
  [%expect
    {|
    const("const") [("[") ident("a") ,(",") ident("b") ]("]") =("=") ident("pair") newline("\n") const("const")
    ident("Point") {("{") ident("x") ,(",") ident("y") }("}") =("=") ident("p") newline("\n") var("var") [("[") ident("c")
    ,(",") ident("d") ]("]") =("=") ident("pair") newline("\n") var("var") ident("Point") {("{") ident("x") ,(",")
    ident("y") }("}") =("=") ident("p") newline("\n") eof("")
    |}]

let%expect_test "unit: function declaration with colon return" =
  print_kinds
    {|fn add(a: i32, b: i32): i32 {
    return a + b
}
fn inferred(x: i32) {
    return x
}
fn no_return(): void {}
|};
  [%expect
    {|
    fn("fn") ident("add") (("(") ident("a") :(":") ident("i32") ,(",") ident("b") :(":") ident("i32") )(")") :(":")
    ident("i32") {("{") newline("\n") return("return") ident("a") +("+") ident("b") newline("\n") }("}") newline("\n")
    fn("fn") ident("inferred") (("(") ident("x") :(":") ident("i32") )(")") {("{") newline("\n") return("return") ident("x")
    newline("\n") }("}") newline("\n") fn("fn") ident("no_return") (("(") )(")") :(":") ident("void") {("{") }("}")
    newline("\n") eof("")
    |}]

let%expect_test "unit: function declaration with tuple return type" =
  print_kinds
    {|fn add(a: i32, b: i32): i32 {
    return a + b
}
fn tuple_result(): (i32, str) {
    return [1, "one"]
}
|};
  [%expect
    {|
    fn("fn") ident("add") (("(") ident("a") :(":") ident("i32") ,(",") ident("b") :(":") ident("i32") )(")") :(":")
    ident("i32") {("{") newline("\n") return("return") ident("a") +("+") ident("b") newline("\n") }("}") newline("\n")
    fn("fn") ident("tuple_result") (("(") )(")") :(":") (("(") ident("i32") ,(",") ident("str") )(")") {("{") newline("\n")
    return("return") [("[") int("1") ,(",") string("\"one\"") ]("]") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: function visibility" =
  print_kinds
    {|pub fn exported(x: i32): i32 { return x }
pub(package) fn package_visible(x: i32): i32 { return x }
fn private_fn(x: i32): i32 { return x }
|};
  [%expect
    {|
    pub("pub") fn("fn") ident("exported") (("(") ident("x") :(":") ident("i32") )(")") :(":") ident("i32") {("{")
    return("return") ident("x") }("}") newline("\n") pub("pub") (("(") ident("package") )(")") fn("fn")
    ident("package_visible") (("(") ident("x") :(":") ident("i32") )(")") :(":") ident("i32") {("{") return("return")
    ident("x") }("}") newline("\n") fn("fn") ident("private_fn") (("(") ident("x") :(":") ident("i32") )(")") :(":")
    ident("i32") {("{") return("return") ident("x") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: function rest parameter" =
  print_kinds {|fn sum(...values: []i64): i64 {
    return 0
}
|};
  [%expect
    {|
    fn("fn") ident("sum") (("(") ...("...") ident("values") :(":") [("[") ]("]") ident("i64") )(")") :(":") ident("i64")
    {("{") newline("\n") return("return") int("0") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: comptime function parameter" =
  print_kinds {|fn pow(comptime base: i32, exp: u32): i32 {
    return base
}
|};
  [%expect
    {|
    fn("fn") ident("pow") (("(") comptime("comptime") ident("base") :(":") ident("i32") ,(",") ident("exp") :(":")
    ident("u32") )(")") :(":") ident("i32") {("{") newline("\n") return("return") ident("base") newline("\n") }("}")
    newline("\n") eof("")
    |}]

let%expect_test "unit: method receiver parameter" =
  print_kinds {|fn length(self: *Point): f64 {
    return self.x
}
|};
  [%expect
    {|
    fn("fn") ident("length") (("(") ident("self") :(":") *("*") ident("Point") )(")") :(":") ident("f64") {("{")
    newline("\n") return("return") ident("self") .(".") ident("x") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: struct declaration" =
  print_kinds
    {|struct Point { x: f64, y: f64 }
struct Config {
    path: str
    retries?: u32
}
|};
  [%expect
    {|
    struct("struct") ident("Point") {("{") ident("x") :(":") ident("f64") ,(",") ident("y") :(":") ident("f64") }("}")
    newline("\n") struct("struct") ident("Config") {("{") newline("\n") ident("path") :(":") ident("str") newline("\n")
    ident("retries") ?("?") :(":") ident("u32") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: struct field attributes" =
  print_kinds
    {|struct Header {
    #[align(8)]
    len: u64,
    #[align(1)]
    tag: u8,
}
|};
  [%expect
    {|
    struct("struct") ident("Header") {("{") newline("\n") #[("#[") ident("align") (("(") int("8") )(")") ]("]")
    newline("\n") ident("len") :(":") ident("u64") ,(",") newline("\n") #[("#[") ident("align") (("(") int("1") )(")")
    ]("]") newline("\n") ident("tag") :(":") ident("u8") ,(",") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: struct layout attributes" =
  print_kinds
    {|#[c]
struct CHeader {
    kind: i32,
    size: usize,
}
#[packed]
struct Packed {
    tag: u8,
    payload: u64,
}
#[align(16)]
struct Aligned {
    value: u32,
}
|};
  [%expect
    {|
    #[("#[") ident("c") ]("]") newline("\n") struct("struct") ident("CHeader") {("{") newline("\n") ident("kind") :(":")
    ident("i32") ,(",") newline("\n") ident("size") :(":") ident("usize") ,(",") newline("\n") }("}") newline("\n") #[("#[")
    ident("packed") ]("]") newline("\n") struct("struct") ident("Packed") {("{") newline("\n") ident("tag") :(":")
    ident("u8") ,(",") newline("\n") ident("payload") :(":") ident("u64") ,(",") newline("\n") }("}") newline("\n") #[("#[")
    ident("align") (("(") int("16") )(")") ]("]") newline("\n") struct("struct") ident("Aligned") {("{") newline("\n")
    ident("value") :(":") ident("u32") ,(",") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: tag-only enum" =
  print_kinds {|enum Color : u8 {
    Red = 0,
    Green = 1,
    Blue,
}
|};
  [%expect
    {|
    enum("enum") ident("Color") :(":") ident("u8") {("{") newline("\n") ident("Red") =("=") int("0") ,(",") newline("\n")
    ident("Green") =("=") int("1") ,(",") newline("\n") ident("Blue") ,(",") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: payload enum" =
  print_kinds
    {|enum Shape {
    Circle(radius: f64),
    Rect(w: f64, h: f64),
    Empty,
}
|};
  [%expect
    {|
    enum("enum") ident("Shape") {("{") newline("\n") ident("Circle") (("(") ident("radius") :(":") ident("f64") )(")")
    ,(",") newline("\n") ident("Rect") (("(") ident("w") :(":") ident("f64") ,(",") ident("h") :(":") ident("f64") )(")")
    ,(",") newline("\n") ident("Empty") ,(",") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: error enum" =
  print_kinds
    {|enum(error) FileError {
    FileNotFound,
    PermissionDenied,
    OutOfMemory,
}
|};
  [%expect
    {|
    enum("enum") (("(") error("error") )(")") ident("FileError") {("{") newline("\n") ident("FileNotFound") ,(",")
    newline("\n") ident("PermissionDenied") ,(",") newline("\n") ident("OutOfMemory") ,(",") newline("\n") }("}")
    newline("\n") eof("")
    |}]

let%expect_test "unit: type alias declaration" =
  print_kinds
    {|type Meters = f64
type Point = { x: f64, y: f64 }
type P2Alias = P2
type Callback = fn(x: i32): i32
|};
  [%expect
    {|
    type("type") ident("Meters") =("=") ident("f64") newline("\n") type("type") ident("Point") =("=") {("{") ident("x")
    :(":") ident("f64") ,(",") ident("y") :(":") ident("f64") }("}") newline("\n") type("type") ident("P2Alias") =("=")
    ident("P2") newline("\n") type("type") ident("Callback") =("=") fn("fn") (("(") ident("x") :(":") ident("i32") )(")")
    :(":") ident("i32") newline("\n") eof("")
    |}]

let%expect_test "unit: extern declaration" =
  print_kinds
    {|extern "c" fn puts(s: [*:0]u8): i32
extern "C" fn malloc(size: usize): ?*anyopaque
extern "c" fn free(p: ?*anyopaque)
extern "c" fn printf(fmt: [*:0]u8, ...): i32
|};
  [%expect
    {|
    extern("extern") string("\"c\"") fn("fn") ident("puts") (("(") ident("s") :(":") [("[") *("*") :(":") int("0") ]("]")
    ident("u8") )(")") :(":") ident("i32") newline("\n") extern("extern") string("\"C\"") fn("fn") ident("malloc") (("(")
    ident("size") :(":") ident("usize") )(")") :(":") ?("?") *("*") ident("anyopaque") newline("\n") extern("extern")
    string("\"c\"") fn("fn") ident("free") (("(") ident("p") :(":") ?("?") *("*") ident("anyopaque") )(")") newline("\n")
    extern("extern") string("\"c\"") fn("fn") ident("printf") (("(") ident("fmt") :(":") [("[") *("*") :(":") int("0")
    ]("]") ident("u8") ,(",") ...("...") )(")") :(":") ident("i32") newline("\n") eof("")
    |}]

let%expect_test "unit: extern declaration attributes" =
  print_kinds
    {|#[link]
extern "c" fn puts(s: [*:0]u8): i32
#[callconv("sysv64")]
extern "c" fn sysv_call(x: i32): i32
#[callconv("win64")]
extern "c" fn win_call(x: i32): i32
#[callconv("stdcall")]
extern "c" fn stdcall_call(x: i32): i32
#[callconv("naked")]
extern "c" fn naked_call(x: i32): i32
#[blocking]
extern "c" fn blocking_call(x: i32): void
|};
  [%expect
    {|
    #[("#[") ident("link") ]("]") newline("\n") extern("extern") string("\"c\"") fn("fn") ident("puts") (("(") ident("s")
    :(":") [("[") *("*") :(":") int("0") ]("]") ident("u8") )(")") :(":") ident("i32") newline("\n") #[("#[")
    ident("callconv") (("(") string("\"sysv64\"") )(")") ]("]") newline("\n") extern("extern") string("\"c\"") fn("fn")
    ident("sysv_call") (("(") ident("x") :(":") ident("i32") )(")") :(":") ident("i32") newline("\n") #[("#[")
    ident("callconv") (("(") string("\"win64\"") )(")") ]("]") newline("\n") extern("extern") string("\"c\"") fn("fn")
    ident("win_call") (("(") ident("x") :(":") ident("i32") )(")") :(":") ident("i32") newline("\n") #[("#[")
    ident("callconv") (("(") string("\"stdcall\"") )(")") ]("]") newline("\n") extern("extern") string("\"c\"") fn("fn")
    ident("stdcall_call") (("(") ident("x") :(":") ident("i32") )(")") :(":") ident("i32") newline("\n") #[("#[")
    ident("callconv") (("(") string("\"naked\"") )(")") ]("]") newline("\n") extern("extern") string("\"c\"") fn("fn")
    ident("naked_call") (("(") ident("x") :(":") ident("i32") )(")") :(":") ident("i32") newline("\n") #[("#[")
    ident("blocking") ]("]") newline("\n") extern("extern") string("\"c\"") fn("fn") ident("blocking_call") (("(")
    ident("x") :(":") ident("i32") )(")") :(":") ident("void") newline("\n") eof("")
    |}]

let%expect_test "unit: import binding" =
  print_kinds
    {|const mem = @import("mem")
const json = @import("encoding/json")
const sibling = @import("./helper")
|};
  [%expect
    {|
    const("const") ident("mem") =("=") intrinsic("@import") (("(") string("\"mem\"") )(")") newline("\n") const("const")
    ident("json") =("=") intrinsic("@import") (("(") string("\"encoding/json\"") )(")") newline("\n") const("const")
    ident("sibling") =("=") intrinsic("@import") (("(") string("\"./helper\"") )(")") newline("\n") eof("")
    |}]

let%expect_test "unit: item attributes" =
  print_kinds
    {|#[thread_local]
var counter: u32 = 0
#[inline(always)]
fn fast(): void {}
#[inline(never)]
fn slow(): void {}
#[cold]
fn rarely(): void {}
#[deprecated("use new_fn")]
#[allow(unused)]
fn old_fn(): void {}
#[max_stack(64)]
fn bounded(): void {}
#[repr(i32)]
enum(error) FfiError { BadInput, BadOutput }
#[repr(C)]
struct ReprHeader { kind: i32 }
|};
  [%expect
    {|
    #[("#[") ident("thread_local") ]("]") newline("\n") var("var") ident("counter") :(":") ident("u32") =("=") int("0")
    newline("\n") #[("#[") ident("inline") (("(") ident("always") )(")") ]("]") newline("\n") fn("fn") ident("fast") (("(")
    )(")") :(":") ident("void") {("{") }("}") newline("\n") #[("#[") ident("inline") (("(") ident("never") )(")") ]("]")
    newline("\n") fn("fn") ident("slow") (("(") )(")") :(":") ident("void") {("{") }("}") newline("\n") #[("#[")
    ident("cold") ]("]") newline("\n") fn("fn") ident("rarely") (("(") )(")") :(":") ident("void") {("{") }("}")
    newline("\n") #[("#[") ident("deprecated") (("(") string("\"use new_fn\"") )(")") ]("]") newline("\n") #[("#[")
    ident("allow") (("(") ident("unused") )(")") ]("]") newline("\n") fn("fn") ident("old_fn") (("(") )(")") :(":")
    ident("void") {("{") }("}") newline("\n") #[("#[") ident("max_stack") (("(") int("64") )(")") ]("]") newline("\n")
    fn("fn") ident("bounded") (("(") )(")") :(":") ident("void") {("{") }("}") newline("\n") #[("#[") ident("repr") (("(")
    ident("i32") )(")") ]("]") newline("\n") enum("enum") (("(") error("error") )(")") ident("FfiError") {("{")
    ident("BadInput") ,(",") ident("BadOutput") }("}") newline("\n") #[("#[") ident("repr") (("(") ident("C") )(")") ]("]")
    newline("\n") struct("struct") ident("ReprHeader") {("{") ident("kind") :(":") ident("i32") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: function attributes" =
  print_kinds
    {|#[naked]
fn naked_body(): void {
    asm("ret")
}
#[interrupt]
fn interrupt_handler(): void {}
#[no_rt]
fn no_runtime(): void {}
|};
  [%expect
    {|
    #[("#[") ident("naked") ]("]") newline("\n") fn("fn") ident("naked_body") (("(") )(")") :(":") ident("void") {("{")
    newline("\n") asm("asm") (("(") string("\"ret\"") )(")") newline("\n") }("}") newline("\n") #[("#[") ident("interrupt")
    ]("]") newline("\n") fn("fn") ident("interrupt_handler") (("(") )(")") :(":") ident("void") {("{") }("}") newline("\n")
    #[("#[") ident("no_rt") ]("]") newline("\n") fn("fn") ident("no_runtime") (("(") )(")") :(":") ident("void") {("{")
    }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: test block" =
  print_kinds
    {|#[tag("fast")]
test "addition works" {
    assert(1 + 1 == 2, "math is broken")
    debug_assert(1 < 2, "ordering")
}
|};
  [%expect
    {|
    #[("#[") ident("tag") (("(") string("\"fast\"") )(")") ]("]") newline("\n") ident("test") string("\"addition works\"")
    {("{") newline("\n") ident("assert") (("(") int("1") +("+") int("1") ==("==") int("2") ,(",")
    string("\"math is broken\"") )(")") newline("\n") ident("debug_assert") (("(") int("1") <("<") int("2") ,(",")
    string("\"ordering\"") )(")") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: benchmark block" =
  print_kinds {|bench "loop" {
    x = 1 + 1
}
|};
  [%expect
    {|
    ident("bench") string("\"loop\"") {("{") newline("\n") ident("x") =("=") int("1") +("+") int("1") newline("\n") }("}")
    newline("\n") eof("")
    |}]
