(* Golden parser snapshots: expressions, precedence (D-SYN-6), statements
   and control flow (docs/03-06). *)

let%expect_test "precedence and associativity" =
  List.iter Test_harness.print_expr
    [
      "a + b * c - d / e % f";
      "a * b + c";
      "-x * y";
      "!a && b || c";
      "a << 2 >> 1";
      "flags & 0xFF | extra ^ mask";
      "a < b && c >= d || e != f";
      "a +% b -% c *% d";
      "a +| b -| c *| d";
      "0..n";
      "0..=n";
      "maybe || 0";
      "a + b == c";
    ];
  [%expect
    {|
    (binary - (binary + (name a) (binary * (name b) (name c))) (binary % (binary / (name d) (name e)) (name f)))
    (binary + (binary * (name a) (name b)) (name c))
    (binary * (unary - (name x)) (name y))
    (binary || (binary && (unary ! (name a)) (name b)) (name c))
    (binary >> (binary << (name a) (literal 2)) (literal 1))
    (binary | (binary & (name flags) (literal 0xFF)) (binary ^ (name extra) (name mask)))
    (binary || (binary && (binary < (name a) (name b)) (binary >= (name c) (name d))) (binary != (name e) (name f)))
    (binary -% (binary +% (name a) (name b)) (binary *% (name c) (name d)))
    (binary -| (binary +| (name a) (name b)) (binary *| (name c) (name d)))
    (range (literal 0) (name n))
    (range-inclusive (literal 0) (name n))
    (binary || (name maybe) (literal 0))
    (binary == (binary + (name a) (name b)) (name c))
    |}]

let%expect_test "postfix and calls" =
  List.iter Test_harness.print_expr
    [
      "object.field.method(1, \"two\")";
      "items[0]";
      "items[1..]";
      "items[1..3]";
      "items[1..=3]";
      "items[..3]";
      "pair.0";
      "fs.open(path)?";
      "fs.read_file(path)??";
      "maybe.?";
      "get_pair().0?.field[1].?";
      "add_all(...values)";
      "Shape.Circle(radius: 2.0)";
      "Color.Red";
      ".linux";
      "u8(x)";
      "[]u8(buffer)";
      "error.Context(FileError.FileNotFound, \"no such file\")";
      "@size_of(u32)";
      "@offset_of(Buffer, len)";
      "@import(\"mem\")";
    ];
  [%expect
    {|
    (call (field (field (name object) field) method) (arg (literal 1)) (arg (literal "two")))
    (index (name items) (literal 0))
    (slice (name items) (literal 1) _)
    (slice (name items) (literal 1) (literal 3))
    (slice-inclusive (name items) (literal 1) (literal 3))
    (slice (name items) _ (literal 3))
    (tuple-index (name pair) 0)
    (propagate (call (field (name fs) open) (arg (name path))))
    (propagate (propagate (call (field (name fs) read_file) (arg (name path)))))
    (unwrap-optional (name maybe))
    (unwrap-optional (index (field (propagate (tuple-index (call (name get_pair)) 0)) field) (literal 1)))
    (call (name add_all) (arg spread (name values)))
    (call (field (name Shape) Circle) (arg (name radius) (literal 2.0)))
    (field (name Color) Red)
    (dot-shorthand linux)
    (call (name u8) (arg (name x)))
    (call (type-expr (ty-slice (ty-name u8))) (arg (name buffer)))
    (call (field (name error) Context) (arg (field (name FileError) FileNotFound)) (arg (literal "no such file")))
    (intrinsic @size_of (type-expr (ty-name u32)))
    (intrinsic @offset_of (type-expr (ty-name Buffer)) (name len))
    (intrinsic @import (literal "mem"))
    |}]

let%expect_test "literals and closures" =
  List.iter Test_harness.print_expr
    [
      "[1, 2, 3]";
      "[7, \"a\"]";
      "{ w: 3.0, h: 4.0 }";
      "Point { x: 0.0, y: 0.0 }";
      "fn(x: i32): i32 { return x + 1 }";
      "fn[alloc](x: i32): i32 { return x }";
      "true";
      "null";
      "'a'";
    ];
  [%expect
    {|
    (list (literal 1) (literal 2) (literal 3))
    (list (literal 7) (literal "a"))
    (record (field w (literal 3.0)) (field h (literal 4.0)))
    (record Point (field x (literal 0.0)) (field y (literal 0.0)))
    (closure (sig (param x (ty-name i32)) (ret (ty-name i32))) (block (return (binary + (name x) (literal 1)))))
    (closure (sig (capture alloc) (param x (ty-name i32)) (ret (ty-name i32))) (block (return (name x))))
    (literal true)
    (null)
    (literal 'a')
    |}]

let%expect_test "control flow statements" =
  Test_harness.print_file
    {|fn f(n: i32, maybe: ?i32): i32 {
    if n == 0 {
        return 0
    } else if n < 0 {
        return -1
    } else {
        x = n
    }
    label = if n > 0 { "yes" } else { "no" }
    if (maybe) |value| {
        use(value)
    } else {
        missing()
    }
    for i in 0..n {
        use(i)
    }
    for item in collection {
        use(item)
    }
    while n > 0 {
        n -= 1
    }
    file = fs.open(path)?
    defer file.close()
    errdefer alloc.free(buf)
    [a, b] = pair
    Point { x, y } = p
    var [c, d] = pair
    unsafe {
        *ptr = value
    }
    return n
}
|};
  [%expect
    {| (fn private f (sig (param n (ty-name i32)) (param maybe (ty-optional (ty-name i32))) (ret (ty-name i32))) (block (expr-stmt (if (binary == (name n) (literal 0)) (block (return (literal 0))) (else (if (binary < (name n) (literal 0)) (block (return (unary - (literal 1)))) (else (block (assign (name x) = (name n)))))))) (assign (name label) = (if (binary > (name n) (literal 0)) (block (expr-stmt (literal "yes"))) (else (block (expr-stmt (literal "no")))))) (expr-stmt (if (name maybe) (capture value) (block (expr-stmt (call (name use) (arg (name value))))) (else (block (expr-stmt (call (name missing))))))) (for (pat-name i) (range (literal 0) (name n)) (block (expr-stmt (call (name use) (arg (name i)))))) (for (pat-name item) (name collection) (block (expr-stmt (call (name use) (arg (name item)))))) (expr-stmt (while (binary > (name n) (literal 0)) (block (assign (name n) -= (literal 1))))) (assign (name file) = (propagate (call (field (name fs) open) (arg (name path))))) (defer (call (field (name file) close))) (errdefer (call (field (name alloc) free) (arg (name buf)))) (assign (pat-tuple (pat-name a) (pat-name b)) = (name pair)) (assign (pat-record Point x y) = (name p)) (decl (var private (pat-tuple (pat-name c) (pat-name d)) (name pair))) (expr-stmt (unsafe (block (assign (unary * (name ptr)) = (name value))))) (return (name n)))) |}]

let%expect_test "switch arms" =
  Test_harness.print_file
    {|fn describe(shape: Shape, n: i32): str {
    switch shape {
        case Shape.Circle => |radius| { use(radius) }
        case Shape.Rect => |w, h| { use(w + h) }
        case Shape.Empty { return "empty" }
    }
    return switch n {
        case 0 { return "zero" }
        case 1..=9 => { return "small" }
        case 10..99 { return "medium" }
        case m if m > 0 => { return "positive" }
        case _ => { return "other" }
        else { return "unreachable" }
    }
}
|};
  [%expect
    {| (fn private describe (sig (param shape (ty-name Shape)) (param n (ty-name i32)) (ret (ty-name str))) (block (expr-stmt (switch (name shape) (arm (pat-path Shape.Circle) (payload radius) (block (expr-stmt (call (name use) (arg (name radius)))))) (arm (pat-path Shape.Rect) (payload w h) (block (expr-stmt (call (name use) (arg (binary + (name w) (name h))))))) (arm (pat-path Shape.Empty) (block (return (literal "empty")))))) (return (switch (name n) (arm (pat-literal 0) (block (return (literal "zero")))) (arm (pat-range-inclusive (literal 1) (literal 9)) (block (return (literal "small")))) (arm (pat-range (literal 10) (literal 99)) (block (return (literal "medium")))) (arm (pat-name m) (guard (binary > (name m) (literal 0))) (block (return (literal "positive")))) (arm (pat-wildcard) (block (return (literal "other")))) (arm else (block (return (literal "unreachable")))))))) |}]

let%expect_test "labels comptime asm scope" =
  Test_harness.print_file
    {|fn f(): void {
    :outer while true {
        for item in items {
            if item < 0 {
                continue :outer
            }
            if item == 10 {
                break :outer
            }
        }
        break
    }
    const LIMIT = comptime {
        var n = 1
        while (n < 1000) n *= 2
        break n
    }
    comptime if (builtin.os == .linux) {
        const PLATFORM = "linux"
    } else {
        const PLATFORM = "other"
    }
    thread.scope {
        handle = thread.spawn(fn(x: i32): i32 { return x }, [42])
        result = handle.join()?
    }
    asm("nop")
    asm("add {0}, {1}", [x, y] : outputs, "memory" : clobbers)
}
|};
  [%expect
    {| (fn private f (sig (ret (ty-name void))) (block (expr-stmt (while (label outer) (literal true) (block (for (pat-name item) (name items) (block (expr-stmt (if (binary < (name item) (literal 0)) (block (continue (label outer))))) (expr-stmt (if (binary == (name item) (literal 10)) (block (break (label outer))))))) (break)))) (decl (const private (pat-name LIMIT) (comptime (block (decl (var private (pat-name n) (literal 1))) (expr-stmt (while (binary < (name n) (literal 1000)) (block (assign (name n) *= (literal 2))))) (break (name n)))))) (expr-stmt (if comptime (binary == (field (name builtin) os) (dot-shorthand linux)) (block (decl (const private (pat-name PLATFORM) (literal "linux")))) (else (block (decl (const private (pat-name PLATFORM) (literal "other"))))))) (expr-stmt (call (field (name thread) scope) (arg (block-expr (block (assign (name handle) = (call (field (name thread) spawn) (arg (closure (sig (param x (ty-name i32)) (ret (ty-name i32))) (block (return (name x))))) (arg (list (literal 42))))) (assign (name result) = (propagate (call (field (name handle) join))))))))) (expr-stmt (asm "nop")) (expr-stmt (asm "add {0}, {1}" (operand (list (name x) (name y)) outputs) (operand (literal "memory") clobbers))))) |}]

let%expect_test "line continuation" =
  Test_harness.print_file
    {|fn f(): i32 {
    total = first +
        second
    called = object.
        method()
    wrapped = calculate(
        1,
        2,
    )
    value =
        1
    return total
}
fn split(x: i32):
    i32 {
    return x
}
|};
  [%expect
    {|
    (fn private f (sig (ret (ty-name i32))) (block (assign (name total) = (binary + (name first) (name second))) (assign (name called) = (call (field (name object) method))) (assign (name wrapped) = (call (name calculate) (arg (literal 1)) (arg (literal 2)))) (assign (name value) = (literal 1)) (return (name total))))
    (fn private split (sig (param x (ty-name i32)) (ret (ty-name i32))) (block (return (name x))))
    |}]

let%expect_test "associativity regressions" =
  List.iter Test_harness.print_expr
    [
      "a - b - c";
      "a / b / c";
      "a && b && c";
      "a || b || c";
      "a & b & c";
      "items[..]";
      "[]u8(buffer)";
      "[16]u8(bytes)";
      "@align_of(u64)";
      "@type_info(Point)";
      "@is_error(result)";
      "0xFF";
      "1_000_000";
      "0x1p3";
      {|r"raw\n"|};
    ];
  [%expect
    {|
    (binary - (binary - (name a) (name b)) (name c))
    (binary / (binary / (name a) (name b)) (name c))
    (binary && (binary && (name a) (name b)) (name c))
    (binary || (binary || (name a) (name b)) (name c))
    (binary & (binary & (name a) (name b)) (name c))
    (slice (name items) _ _)
    (call (type-expr (ty-slice (ty-name u8))) (arg (name buffer)))
    (call (type-expr (ty-array (literal 16) (ty-name u8))) (arg (name bytes)))
    (intrinsic @align_of (type-expr (ty-name u64)))
    (intrinsic @type_info (type-expr (ty-name Point)))
    (intrinsic @is_error (name result))
    (literal 0xFF)
    (literal 1_000_000)
    (literal 0x1p3)
    (literal r"raw\n")
    |}]

let%expect_test "switch guard without arrow" =
  Test_harness.print_file
    {|fn f(n: i32): i32 {
    return switch n {
        case m if m > 0 { return 1 }
        case _ { return 0 }
    }
}
|};
  [%expect
    {| (fn private f (sig (param n (ty-name i32)) (ret (ty-name i32))) (block (return (switch (name n) (arm (pat-name m) (guard (binary > (name m) (literal 0))) (block (return (literal 1)))) (arm (pat-wildcard) (block (return (literal 0)))))))) |}]

let%expect_test "record shorthand and fenced string" =
  Test_harness.print_file
    {|fn f(x: i32, y: i32): Point {
    p = Point { x, y }
    template = ```
hello
```
    return p
}
|};
  [%expect
    {|
    (fn private f (sig (param x (ty-name i32)) (param y (ty-name i32)) (ret (ty-name Point))) (block (assign (name p) = (record Point (field x (name x)) (field y (name y)))) (assign (name template) = (literal ```
    hello
    ```)) (return (name p))))
    |}]
