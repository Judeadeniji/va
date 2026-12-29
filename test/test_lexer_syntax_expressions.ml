open Va_base
open Test_lexer_syntax_support

let%expect_test "unit: array literal" =
  print_kinds "xs = [1, 2, 3]";
  [%expect
    {| ident("xs") =("=") [("[") int("1") ,(",") int("2") ,(",") int("3") ]("]") eof("") |}]

let%expect_test "unit: tuple literal" =
  print_kinds {|const pair = [7, "a"]|};
  [%expect
    {| const("const") ident("pair") =("=") [("[") int("7") ,(",") string("\"a\"") ]("]") eof("") |}]

let%expect_test "unit: record literal" =
  print_kinds "r = { w: 3.0, h: 4.0 }";
  [%expect
    {| ident("r") =("=") {("{") ident("w") :(":") float("3.0") ,(",") ident("h") :(":") float("4.0") }("}") eof("") |}]

let%expect_test "unit: struct literal" =
  print_kinds "origin = Point { x: 0.0, y: 0.0 }";
  [%expect
    {|
    ident("origin") =("=") ident("Point") {("{") ident("x") :(":") float("0.0") ,(",") ident("y") :(":") float("0.0") }("}")
    eof("")
    |}]

let%expect_test "unit: enum variant access" =
  print_kinds
    {|const color = Color.Red
const shape = Shape.Circle(radius: 2.0)
const failed = FileError.FileNotFound
|};
  [%expect
    {|
    const("const") ident("color") =("=") ident("Color") .(".") ident("Red") newline("\n") const("const") ident("shape")
    =("=") ident("Shape") .(".") ident("Circle") (("(") ident("radius") :(":") float("2.0") )(")") newline("\n")
    const("const") ident("failed") =("=") ident("FileError") .(".") ident("FileNotFound") newline("\n") eof("")
    |}]

let%expect_test "unit: dot shorthand enum value" =
  print_kinds
    {|const platform = .linux
const mode = .release_safe
const err = .UnexpectedEof
|};
  [%expect
    {|
    const("const") ident("platform") =("=") .(".") ident("linux") newline("\n") const("const") ident("mode") =("=") .(".")
    ident("release_safe") newline("\n") const("const") ident("err") =("=") .(".") ident("UnexpectedEof") newline("\n")
    eof("")
    |}]

let%expect_test "unit: member access and calls" =
  print_kinds "value = object.field.method(1, \"two\")";
  [%expect
    {|
    ident("value") =("=") ident("object") .(".") ident("field") .(".") ident("method") (("(") int("1") ,(",")
    string("\"two\"") )(")") eof("")
    |}]

let%expect_test "unit: indexing and tuple fields" =
  print_kinds
    {|const head = items[0]
const tail = items[1..]
const middle = items[1..3]
const inclusive = items[1..=3]
const first = pair.0
const second = pair.1
|};
  [%expect
    {|
    const("const") ident("head") =("=") ident("items") [("[") int("0") ]("]") newline("\n") const("const") ident("tail")
    =("=") ident("items") [("[") int("1") ..("..") ]("]") newline("\n") const("const") ident("middle") =("=") ident("items")
    [("[") int("1") ..("..") int("3") ]("]") newline("\n") const("const") ident("inclusive") =("=") ident("items") [("[")
    int("1") ..=("..=") int("3") ]("]") newline("\n") const("const") ident("first") =("=") ident("pair") .(".") int("0")
    newline("\n") const("const") ident("second") =("=") ident("pair") .(".") int("1") newline("\n") eof("")
    |}]

let%expect_test "unit: call arguments and trailing comma" =
  print_kinds {|const result = compute(
    1,
    "two",
    [3, 4],
)
|};
  [%expect
    {|
    const("const") ident("result") =("=") ident("compute") (("(") newline("\n") int("1") ,(",") newline("\n")
    string("\"two\"") ,(",") newline("\n") [("[") int("3") ,(",") int("4") ]("]") ,(",") newline("\n") )(")") newline("\n")
    eof("")
    |}]

let%expect_test "unit: line continuation" =
  print_kinds
    {|const total = first +
    second
const called = object.
    method()
const wrapped = calculate(
    1,
    2,
)
value =
    1
fn split(x: i32):
    i32 {
    x
}
|};
  [%expect
    {|
    const("const") ident("total") =("=") ident("first") +("+") newline("\n") ident("second") newline("\n") const("const")
    ident("called") =("=") ident("object") .(".") newline("\n") ident("method") (("(") )(")") newline("\n") const("const")
    ident("wrapped") =("=") ident("calculate") (("(") newline("\n") int("1") ,(",") newline("\n") int("2") ,(",")
    newline("\n") )(")") newline("\n") ident("value") =("=") newline("\n") int("1") newline("\n") fn("fn") ident("split")
    (("(") ident("x") :(":") ident("i32") )(")") :(":") newline("\n") ident("i32") {("{") newline("\n") ident("x")
    newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: spread call argument" =
  print_kinds "sum = add_all(...values)";
  [%expect
    {| ident("sum") =("=") ident("add_all") (("(") ...("...") ident("values") )(")") eof("") |}]

let%expect_test "unit: postfix error propagation" =
  print_kinds {|const file = fs.open(path)?
const data = fs.read_file(path)??
|};
  [%expect
    {|
    const("const") ident("file") =("=") ident("fs") .(".") ident("open") (("(") ident("path") )(")") ?("?") newline("\n")
    const("const") ident("data") =("=") ident("fs") .(".") ident("read_file") (("(") ident("path") )(")") ?("?") ?("?")
    newline("\n") eof("")
    |}]

let%expect_test "unit: postfix optional unwrap" =
  print_kinds {|const value = maybe.?
const nested = maybe.?.?
|};
  [%expect
    {|
    const("const") ident("value") =("=") ident("maybe") .?(".?") newline("\n") const("const") ident("nested") =("=")
    ident("maybe") .?(".?") .?(".?") newline("\n") eof("")
    |}]

let%expect_test "unit: fallback operator" =
  print_kinds "value = maybe || 0";
  [%expect {| ident("value") =("=") ident("maybe") ||("||") int("0") eof("") |}]

let%expect_test "unit: explicit conversion" =
  print_kinds
    {|const byte = u8(x)
const float_value = f64(count)
const slice = []u8(buffer)
|};
  [%expect
    {|
    const("const") ident("byte") =("=") ident("u8") (("(") ident("x") )(")") newline("\n") const("const")
    ident("float_value") =("=") ident("f64") (("(") ident("count") )(")") newline("\n") const("const") ident("slice") =("=")
    [("[") ]("]") ident("u8") (("(") ident("buffer") )(")") newline("\n") eof("")
    |}]

let%expect_test "unit: unary expressions" =
  print_kinds
    {|const negated = -x
const inverted = ~bits
const not_flag = !flag
const address = &value
const deref = *ptr
|};
  [%expect
    {|
    const("const") ident("negated") =("=") -("-") ident("x") newline("\n") const("const") ident("inverted") =("=") ~("~")
    ident("bits") newline("\n") const("const") ident("not_flag") =("=") !("!") ident("flag") newline("\n") const("const")
    ident("address") =("=") &("&") ident("value") newline("\n") const("const") ident("deref") =("=") *("*") ident("ptr")
    newline("\n") eof("")
    |}]

let%expect_test "unit: binary expressions" =
  print_kinds
    {|const result = a + b * c - d / e % f
const mask = flags & 0xFF
const combined = left | right ^ extra
const shifted = value << 2 >> 1
const ordered = a < b && c >= d || e != f
|};
  [%expect
    {|
    const("const") ident("result") =("=") ident("a") +("+") ident("b") *("*") ident("c") -("-") ident("d") /("/") ident("e")
    %("%") ident("f") newline("\n") const("const") ident("mask") =("=") ident("flags") &("&") int("0xFF") newline("\n")
    const("const") ident("combined") =("=") ident("left") |("|") ident("right") ^("^") ident("extra") newline("\n")
    const("const") ident("shifted") =("=") ident("value") <<("<<") int("2") >>(">>") int("1") newline("\n") const("const")
    ident("ordered") =("=") ident("a") <("<") ident("b") &&("&&") ident("c") >=(">=") ident("d") ||("||") ident("e")
    !=("!=") ident("f") newline("\n") eof("")
    |}]

let%expect_test "unit: range expressions" =
  print_kinds {|const exclusive = 0..n
const inclusive = 0..=n
|};
  [%expect
    {|
    const("const") ident("exclusive") =("=") int("0") ..("..") ident("n") newline("\n") const("const") ident("inclusive")
    =("=") int("0") ..=("..=") ident("n") newline("\n") eof("")
    |}]

let%expect_test "unit: closure expressions" =
  print_kinds
    {|const f = fn(x: i32): i32 { return x + 1 }
const g = fn(x: i32) { return x * 2 }
const h = fn() { return 42 }
|};
  [%expect
    {|
    const("const") ident("f") =("=") fn("fn") (("(") ident("x") :(":") ident("i32") )(")") :(":") ident("i32") {("{")
    return("return") ident("x") +("+") int("1") }("}") newline("\n") const("const") ident("g") =("=") fn("fn") (("(")
    ident("x") :(":") ident("i32") )(")") {("{") return("return") ident("x") *("*") int("2") }("}") newline("\n")
    const("const") ident("h") =("=") fn("fn") (("(") )(")") {("{") return("return") int("42") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: allocator closure capture" =
  print_kinds
    {|const f = fn[alloc](x: i32): i32 { return x }
const f_with_buffer = fn[scratch](x: i32): i32 { return x }
|};
  [%expect
    {|
    const("const") ident("f") =("=") fn("fn") [("[") ident("alloc") ]("]") (("(") ident("x") :(":") ident("i32") )(")")
    :(":") ident("i32") {("{") return("return") ident("x") }("}") newline("\n") const("const") ident("f_with_buffer") =("=")
    fn("fn") [("[") ident("scratch") ]("]") (("(") ident("x") :(":") ident("i32") )(")") :(":") ident("i32") {("{")
    return("return") ident("x") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: error context expression" =
  print_kinds
    {|return error.Context(FileError.FileNotFound, "config.va: no such file")
|};
  [%expect
    {|
    return("return") error("error") .(".") ident("Context") (("(") ident("FileError") .(".") ident("FileNotFound") ,(",")
    string("\"config.va: no such file\"") )(")") newline("\n") eof("")
    |}]

let%expect_test "unit: intrinsic expressions" =
  print_kinds
    {|const size = @size_of(u32)
const align = @align_of(u32)
const offset = @offset_of(Buffer, len)
const narrowed = @int_cast(value)
const truncated = @truncate(value)
const bits = @bit_cast(value)
const ptr = @ptr_cast(raw)
const failed = @is_error(result)
const info = @type_info(u32)
|};
  [%expect
    {|
    const("const") ident("size") =("=") intrinsic("@size_of") (("(") ident("u32") )(")") newline("\n") const("const")
    ident("align") =("=") intrinsic("@align_of") (("(") ident("u32") )(")") newline("\n") const("const") ident("offset")
    =("=") intrinsic("@offset_of") (("(") ident("Buffer") ,(",") ident("len") )(")") newline("\n") const("const")
    ident("narrowed") =("=") intrinsic("@int_cast") (("(") ident("value") )(")") newline("\n") const("const")
    ident("truncated") =("=") intrinsic("@truncate") (("(") ident("value") )(")") newline("\n") const("const") ident("bits")
    =("=") intrinsic("@bit_cast") (("(") ident("value") )(")") newline("\n") const("const") ident("ptr") =("=")
    intrinsic("@ptr_cast") (("(") ident("raw") )(")") newline("\n") const("const") ident("failed") =("=")
    intrinsic("@is_error") (("(") ident("result") )(")") newline("\n") const("const") ident("info") =("=")
    intrinsic("@type_info") (("(") ident("u32") )(")") newline("\n") eof("")
    |}]

let%expect_test "unit: block expression" =
  print_kinds {|const value = {
    const a = 1
    const b = 2
    a + b
}
|};
  [%expect
    {|
    const("const") ident("value") =("=") {("{") newline("\n") const("const") ident("a") =("=") int("1") newline("\n")
    const("const") ident("b") =("=") int("2") newline("\n") ident("a") +("+") ident("b") newline("\n") }("}") newline("\n")
    eof("")
    |}]

let%expect_test "unit: subscript and slicing with expression bounds" =
  print_kinds
    {|const item = items[index]
const segment = items[start..end]
const inclusive = items[start..=end]
|};
  [%expect
    {|
    const("const") ident("item") =("=") ident("items") [("[") ident("index") ]("]") newline("\n") const("const")
    ident("segment") =("=") ident("items") [("[") ident("start") ..("..") ident("end") ]("]") newline("\n") const("const")
    ident("inclusive") =("=") ident("items") [("[") ident("start") ..=("..=") ident("end") ]("]") newline("\n") eof("")
    |}]

let%expect_test "unit: chained postfix operators" =
  print_kinds {|const value = get_pair().0?.field[1].?
|};
  [%expect
    {|
    const("const") ident("value") =("=") ident("get_pair") (("(") )(")") .(".") int("0") ?("?") .(".") ident("field") [("[")
    int("1") ]("]") .?(".?") newline("\n") eof("")
    |}]
