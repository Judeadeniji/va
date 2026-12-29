(* Golden parser snapshots: declarations (docs/01 D-SYN-8, docs/02, 05, 08,
   14). Output is the canonical Ast_pp S-expression. *)

let%expect_test "bindings" =
  Test_harness.print_file
    {|const count: u32 = 0
const greeting = "hello"
const name: i32 = 42
var total: i32 = 0
var inferred = 1
var zeroed: u32
comptime const LIMIT: i32 = 100
const mem = @import("mem")
|};
  [%expect
    {|
    (const private (pat-name count) (ty-name u32) (literal 0))
    (const private (pat-name greeting) (literal "hello"))
    (const private (pat-name name) (ty-name i32) (literal 42))
    (var private (pat-name total) (ty-name i32) (literal 0))
    (var private (pat-name inferred) (literal 1))
    (var private (pat-name zeroed) (ty-name u32))
    (comptime-const private (pat-name LIMIT) (ty-name i32) (literal 100))
    (const private (pat-name mem) (intrinsic @import (literal "mem")))
    |}]

let%expect_test "functions" =
  Test_harness.print_file
    {|fn add(a: i32, b: i32): i32 {
    return a + b
}
fn inferred(x: i32) {
    x
}
pub fn exported(x: i32): i32 { return x }
pub(package) fn package_visible(x: i32): i32 { return x }
fn sum(...values: []i64): i64 {
    return 0
}
fn pow(comptime base: i32, exp: u32): i32 {
    return base
}
fn length(self: *Point): f64 {
    return self.x
}
fn tuple_result(): (i32, str) {
    return [1, "one"]
}
fn pair_sum([a, b]: [i32, str]): i32 {
    return a
}
|};
  [%expect
    {|
    (fn private add (sig (param a (ty-name i32)) (param b (ty-name i32)) (ret (ty-name i32))) (block (return (binary + (name a) (name b)))))
    (fn private inferred (sig (param x (ty-name i32)) (ret)) (block (expr-stmt (name x))))
    (fn pub exported (sig (param x (ty-name i32)) (ret (ty-name i32))) (block (return (name x))))
    (fn pub(package) package_visible (sig (param x (ty-name i32)) (ret (ty-name i32))) (block (return (name x))))
    (fn private sum (sig (param rest values (ty-slice (ty-name i64))) (ret (ty-name i64))) (block (return (literal 0))))
    (fn private pow (sig (param comptime base (ty-name i32)) (param exp (ty-name u32)) (ret (ty-name i32))) (block (return (name base))))
    (fn private length (sig (param self (ty-pointer (ty-name Point))) (ret (ty-name f64))) (block (return (field (name self) x))))
    (fn private tuple_result (sig (ret (ty-tuple (ty-name i32) (ty-name str)))) (block (return (list (literal 1) (literal "one")))))
    (fn private pair_sum (sig (param (pat-tuple (pat-name a) (pat-name b)) (ty-tuple (ty-name i32) (ty-name str))) (ret (ty-name i32))) (block (return (name a))))
    |}]

let%expect_test "structs enums aliases" =
  Test_harness.print_file
    {|struct Point { x: f64, y: f64 }
struct Config {
    path: str
    retries?: u32
}
#[c]
struct CHeader {
    kind: i32,
    size: usize,
}
enum Color : u8 {
    Red = 0,
    Green = 1,
    Blue,
}
enum Shape {
    Circle(radius: f64),
    Rect(w: f64, h: f64),
    Empty,
}
enum(error) FileError {
    FileNotFound,
    PermissionDenied,
}
type Meters = f64
type PointAlias = { x: f64, y: f64 }
type Callback = fn(x: i32): i32
|};
  [%expect
    {|
    (struct private Point (field x (ty-name f64)) (field y (ty-name f64)))
    (struct private Config (field path (ty-name str)) (field retries optional (ty-name u32)))
    (item (attr c) (struct private CHeader (field kind (ty-name i32)) (field size (ty-name usize))))
    (enum private Color (backing (ty-name u8)) (variant Red (discriminant (literal 0))) (variant Green (discriminant (literal 1))) (variant Blue))
    (enum private Shape (variant Circle (field radius (ty-name f64))) (variant Rect (field w (ty-name f64)) (field h (ty-name f64))) (variant Empty))
    (enum private FileError error (variant FileNotFound) (variant PermissionDenied))
    (type-alias private Meters (ty-name f64))
    (type-alias private PointAlias (ty-record (field x (ty-name f64)) (field y (ty-name f64))))
    (type-alias private Callback (ty-fn (sig (param x (ty-name i32)) (ret (ty-name i32)))))
    |}]

let%expect_test "extern and attributes" =
  Test_harness.print_file
    {|extern "c" fn puts(s: [*:0]u8): i32
extern "C" fn malloc(size: usize): ?*anyopaque
extern "c" fn printf(fmt: [*:0]u8, ...): i32
#[inline(always)]
fn fast(): void {}
#[tag("fast")]
test "addition works" {
    assert(1 + 1 == 2, "math is broken")
}
bench "loop" {
    const x = 1 + 1
}
#[thread_local]
var counter: u32 = 0
|};
  [%expect
    {|
    (fn private puts (extern "c") (sig (param s (ty-sentinel-pointer (literal 0) (ty-name u8))) (ret (ty-name i32))))
    (fn private malloc (extern "C") (sig (param size (ty-name usize)) (ret (ty-optional (ty-pointer (ty-name anyopaque))))))
    (fn private printf (extern "c") (sig (param fmt (ty-sentinel-pointer (literal 0) (ty-name u8))) (param ...) (ret (ty-name i32))))
    (item (attr inline (name always)) (fn private fast (sig (ret (ty-name void))) (block)))
    (item (attr tag (literal "fast")) (test "addition works" (block (expr-stmt (call (name assert) (arg (binary == (binary + (literal 1) (literal 1)) (literal 2))) (arg (literal "math is broken")))))))
    (bench "loop" (block (decl (const private (pat-name x) (binary + (literal 1) (literal 1))))))
    (item (attr thread_local) (var private (pat-name counter) (ty-name u32) (literal 0)))
    |}]

let%expect_test "doc comments attach" =
  Test_harness.print_file
    {|/// Adds two numbers.
/// Second line.
fn add(a: i32, b: i32): i32 { return a + b }
|};
  [%expect
    {| (item (doc line_doc /// Adds two numbers.) (doc line_doc /// Second line.) (fn private add (sig (param a (ty-name i32)) (param b (ty-name i32)) (ret (ty-name i32))) (block (return (binary + (name a) (name b)))))) |}]

let%expect_test "types" =
  List.iter Test_harness.print_type
    [
      "i32";
      "?*Point";
      "?[]u8";
      "[]error";
      "[16]u8";
      "[N]u8";
      "[LEN + 1]u8";
      "[*]T";
      "[*:0]u8";
      "[i32, str]";
      "{ w: f64, h: f64 }";
      "fn(self: *Writer, bytes: []u8): usize | error";
      "fn[alloc](x: i32): i32";
      "\"red\" | \"green\" | \"blue\"";
      "u32 | null";
      "i32 | ParseError";
      "thread.JoinHandle(i32)";
      "mem.Allocator";
      "-1 | 2";
      "never";
    ];
  [%expect
    {|
    (ty-name i32)
    (ty-optional (ty-pointer (ty-name Point)))
    (ty-optional (ty-slice (ty-name u8)))
    (ty-slice (ty-error))
    (ty-array (literal 16) (ty-name u8))
    (ty-array (name N) (ty-name u8))
    (ty-array (binary + (name LEN) (literal 1)) (ty-name u8))
    (ty-many-pointer (ty-name T))
    (ty-sentinel-pointer (literal 0) (ty-name u8))
    (ty-tuple (ty-name i32) (ty-name str))
    (ty-record (field w (ty-name f64)) (field h (ty-name f64)))
    (ty-fn (sig (param self (ty-pointer (ty-name Writer))) (param bytes (ty-slice (ty-name u8))) (ret (ty-union (ty-name usize) (ty-error)))))
    (ty-fn (sig (capture alloc) (param x (ty-name i32)) (ret (ty-name i32))))
    (ty-union (ty-literal "red") (ty-literal "green") (ty-literal "blue"))
    (ty-union (ty-name u32) (ty-null))
    (ty-union (ty-name i32) (ty-name ParseError))
    (ty-applied thread.JoinHandle (ty-name i32))
    (ty-name mem.Allocator)
    (ty-union (ty-literal -1) (ty-literal 2))
    (ty-name never)
    |}]

let%expect_test "visibility and comptime items" =
  Test_harness.print_file
    {|pub struct Point { x: f64, y: f64 }
pub enum Color { Red, Green }
pub type Meters = f64
pub const LIMIT: i32 = 10
fn open(path: str): File | FileError {
    return fs.open(path)?
}
comptime if (builtin.os == .linux) {
    const PLATFORM = "linux"
} else {
    const PLATFORM = "other"
}
|};
  [%expect
    {|
    (struct pub Point (field x (ty-name f64)) (field y (ty-name f64)))
    (enum pub Color (variant Red) (variant Green))
    (type-alias pub Meters (ty-name f64))
    (const pub (pat-name LIMIT) (ty-name i32) (literal 10))
    (fn private open (sig (param path (ty-name str)) (ret (ty-union (ty-name File) (ty-name FileError)))) (block (return (propagate (call (field (name fs) open) (arg (name path)))))))
    (comptime-item (if comptime (binary == (field (name builtin) os) (dot-shorthand linux)) (block (decl (const private (pat-name PLATFORM) (literal "linux")))) (else (block (decl (const private (pat-name PLATFORM) (literal "other")))))))
    |}]
