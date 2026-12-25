open Va_base
open Test_lexer_syntax_support

let%expect_test "unit: array literal" =
  print_kinds "xs = [1, 2, 3]";
  [%expect
    {| ident("xs") =("=") [("[") int("1") ,(",") int("2") ,(",") int("3") ]("]") eof("") |}]

let%expect_test "unit: tuple literal" =
  print_kinds {|pair = [7, "a"]|};
  [%expect
    {| ident("pair") =("=") [("[") int("7") ,(",") string("\"a\"") ]("]") eof("") |}]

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
    {|color = Color.Red
shape = Shape.Circle(radius: 2.0)
failed = FileError.FileNotFound
|};
  [%expect
    {|
    ident("color") =("=") ident("Color") .(".") ident("Red") newline("\n") ident("shape") =("=") ident("Shape") .(".")
    ident("Circle") (("(") ident("radius") :(":") float("2.0") )(")") newline("\n") ident("failed") =("=")
    ident("FileError") .(".") ident("FileNotFound") newline("\n") eof("")
    |}]

let%expect_test "unit: dot shorthand enum value" =
  print_kinds {|platform = .linux
mode = .release_safe
err = .UnexpectedEof
|};
  [%expect
    {|
    ident("platform") =("=") .(".") ident("linux") newline("\n") ident("mode") =("=") .(".") ident("release_safe")
    newline("\n") ident("err") =("=") .(".") ident("UnexpectedEof") newline("\n") eof("")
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
    {|head = items[0]
tail = items[1..]
middle = items[1..3]
inclusive = items[1..=3]
first = pair.0
second = pair.1
|};
  [%expect
    {|
    ident("head") =("=") ident("items") [("[") int("0") ]("]") newline("\n") ident("tail") =("=") ident("items") [("[")
    int("1") ..("..") ]("]") newline("\n") ident("middle") =("=") ident("items") [("[") int("1") ..("..") int("3") ]("]")
    newline("\n") ident("inclusive") =("=") ident("items") [("[") int("1") ..=("..=") int("3") ]("]") newline("\n")
    ident("first") =("=") ident("pair") .(".") int("0") newline("\n") ident("second") =("=") ident("pair") .(".") int("1")
    newline("\n") eof("")
    |}]

let%expect_test "unit: call arguments and trailing comma" =
  print_kinds {|result = compute(
    1,
    "two",
    [3, 4],
)
|};
  [%expect
    {|
    ident("result") =("=") ident("compute") (("(") newline("\n") int("1") ,(",") newline("\n") string("\"two\"") ,(",")
    newline("\n") [("[") int("3") ,(",") int("4") ]("]") ,(",") newline("\n") )(")") newline("\n") eof("")
    |}]

let%expect_test "unit: line continuation" =
  print_kinds
    {|total = first +
    second
called = object.
    method()
wrapped = calculate(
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
    ident("total") =("=") ident("first") +("+") newline("\n") ident("second") newline("\n") ident("called") =("=")
    ident("object") .(".") newline("\n") ident("method") (("(") )(")") newline("\n") ident("wrapped") =("=")
    ident("calculate") (("(") newline("\n") int("1") ,(",") newline("\n") int("2") ,(",") newline("\n") )(")") newline("\n")
    ident("value") =("=") newline("\n") int("1") newline("\n") fn("fn") ident("split") (("(") ident("x") :(":") ident("i32")
    )(")") :(":") newline("\n") ident("i32") {("{") newline("\n") ident("x") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: spread call argument" =
  print_kinds "sum = add_all(...values)";
  [%expect
    {| ident("sum") =("=") ident("add_all") (("(") ...("...") ident("values") )(")") eof("") |}]

let%expect_test "unit: postfix error propagation" =
  print_kinds {|file = fs.open(path)?
data = fs.read_file(path)??
|};
  [%expect
    {|
    ident("file") =("=") ident("fs") .(".") ident("open") (("(") ident("path") )(")") ?("?") newline("\n") ident("data")
    =("=") ident("fs") .(".") ident("read_file") (("(") ident("path") )(")") ?("?") ?("?") newline("\n") eof("")
    |}]

let%expect_test "unit: postfix optional unwrap" =
  print_kinds {|value = maybe.?
nested = maybe.?.?
|};
  [%expect
    {|
    ident("value") =("=") ident("maybe") .?(".?") newline("\n") ident("nested") =("=") ident("maybe") .?(".?") .?(".?")
    newline("\n") eof("")
    |}]

let%expect_test "unit: fallback operator" =
  print_kinds "value = maybe || 0";
  [%expect {| ident("value") =("=") ident("maybe") ||("||") int("0") eof("") |}]

let%expect_test "unit: explicit conversion" =
  print_kinds {|byte = u8(x)
float_value = f64(count)
slice = []u8(buffer)
|};
  [%expect
    {|
    ident("byte") =("=") ident("u8") (("(") ident("x") )(")") newline("\n") ident("float_value") =("=") ident("f64") (("(")
    ident("count") )(")") newline("\n") ident("slice") =("=") [("[") ]("]") ident("u8") (("(") ident("buffer") )(")")
    newline("\n") eof("")
    |}]

let%expect_test "unit: unary expressions" =
  print_kinds
    {|negated = -x
inverted = ~bits
not_flag = !flag
address = &value
deref = *ptr
|};
  [%expect
    {|
    ident("negated") =("=") -("-") ident("x") newline("\n") ident("inverted") =("=") ~("~") ident("bits") newline("\n")
    ident("not_flag") =("=") !("!") ident("flag") newline("\n") ident("address") =("=") &("&") ident("value") newline("\n")
    ident("deref") =("=") *("*") ident("ptr") newline("\n") eof("")
    |}]

let%expect_test "unit: binary expressions" =
  print_kinds
    {|result = a + b * c - d / e % f
mask = flags & 0xFF
combined = left | right ^ extra
shifted = value << 2 >> 1
ordered = a < b && c >= d || e != f
|};
  [%expect
    {|
    ident("result") =("=") ident("a") +("+") ident("b") *("*") ident("c") -("-") ident("d") /("/") ident("e") %("%")
    ident("f") newline("\n") ident("mask") =("=") ident("flags") &("&") int("0xFF") newline("\n") ident("combined") =("=")
    ident("left") |("|") ident("right") ^("^") ident("extra") newline("\n") ident("shifted") =("=") ident("value") <<("<<")
    int("2") >>(">>") int("1") newline("\n") ident("ordered") =("=") ident("a") <("<") ident("b") &&("&&") ident("c")
    >=(">=") ident("d") ||("||") ident("e") !=("!=") ident("f") newline("\n") eof("")
    |}]

let%expect_test "unit: range expressions" =
  print_kinds {|exclusive = 0..n
inclusive = 0..=n
|};
  [%expect
    {|
    ident("exclusive") =("=") int("0") ..("..") ident("n") newline("\n") ident("inclusive") =("=") int("0") ..=("..=")
    ident("n") newline("\n") eof("")
    |}]

let%expect_test "unit: closure expressions" =
  print_kinds
    {|f = fn(x: i32): i32 { x + 1 }
g = fn(x: i32) { x * 2 }
h = fn() { 42 }
|};
  [%expect
    {|
    ident("f") =("=") fn("fn") (("(") ident("x") :(":") ident("i32") )(")") :(":") ident("i32") {("{") ident("x") +("+")
    int("1") }("}") newline("\n") ident("g") =("=") fn("fn") (("(") ident("x") :(":") ident("i32") )(")") {("{") ident("x")
    *("*") int("2") }("}") newline("\n") ident("h") =("=") fn("fn") (("(") )(")") {("{") int("42") }("}") newline("\n")
    eof("")
    |}]

let%expect_test "unit: allocator closure capture" =
  print_kinds
    {|f = fn[alloc](x: i32): i32 { x }
f_with_buffer = fn[scratch](x: i32): i32 { x }
|};
  [%expect
    {|
    ident("f") =("=") fn("fn") [("[") ident("alloc") ]("]") (("(") ident("x") :(":") ident("i32") )(")") :(":") ident("i32")
    {("{") ident("x") }("}") newline("\n") ident("f_with_buffer") =("=") fn("fn") [("[") ident("scratch") ]("]") (("(")
    ident("x") :(":") ident("i32") )(")") :(":") ident("i32") {("{") ident("x") }("}") newline("\n") eof("")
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
    {|size = @size_of(u32)
align = @align_of(u32)
offset = @offset_of(Buffer, len)
narrowed = @int_cast(value)
truncated = @truncate(value)
bits = @bit_cast(value)
ptr = @ptr_cast(raw)
failed = @is_error(result)
info = @type_info(u32)
|};
  [%expect
    {|
    ident("size") =("=") intrinsic("@size_of") (("(") ident("u32") )(")") newline("\n") ident("align") =("=")
    intrinsic("@align_of") (("(") ident("u32") )(")") newline("\n") ident("offset") =("=") intrinsic("@offset_of") (("(")
    ident("Buffer") ,(",") ident("len") )(")") newline("\n") ident("narrowed") =("=") intrinsic("@int_cast") (("(")
    ident("value") )(")") newline("\n") ident("truncated") =("=") intrinsic("@truncate") (("(") ident("value") )(")")
    newline("\n") ident("bits") =("=") intrinsic("@bit_cast") (("(") ident("value") )(")") newline("\n") ident("ptr") =("=")
    intrinsic("@ptr_cast") (("(") ident("raw") )(")") newline("\n") ident("failed") =("=") intrinsic("@is_error") (("(")
    ident("result") )(")") newline("\n") ident("info") =("=") intrinsic("@type_info") (("(") ident("u32") )(")")
    newline("\n") eof("")
    |}]

let%expect_test "unit: block expression" =
  print_kinds {|value = {
    a = 1
    b = 2
    a + b
}
|};
  [%expect
    {|
    ident("value") =("=") {("{") newline("\n") ident("a") =("=") int("1") newline("\n") ident("b") =("=") int("2")
    newline("\n") ident("a") +("+") ident("b") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: subscript and slicing with expression bounds" =
  print_kinds
    {|item = items[index]
segment = items[start..end]
inclusive = items[start..=end]
|};
  [%expect
    {|
    ident("item") =("=") ident("items") [("[") ident("index") ]("]") newline("\n") ident("segment") =("=") ident("items")
    [("[") ident("start") ..("..") ident("end") ]("]") newline("\n") ident("inclusive") =("=") ident("items") [("[")
    ident("start") ..=("..=") ident("end") ]("]") newline("\n") eof("")
    |}]

let%expect_test "unit: chained postfix operators" =
  print_kinds {|value = get_pair().0?.field[1].?
|};
  [%expect
    {|
    ident("value") =("=") ident("get_pair") (("(") )(")") .(".") int("0") ?("?") .(".") ident("field") [("[") int("1")
    ]("]") .?(".?") newline("\n") eof("")
    |}]
