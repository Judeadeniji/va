open Va_base
open Test_lexer_syntax_support

let%expect_test "unit: if/else if/else statement" =
  print_kinds
    {|if condition {
    then_branch()
} else if other {
    else_if_branch()
} else {
    else_branch()
}
|};
  [%expect
    {|
    if("if") ident("condition") {("{") newline("\n") ident("then_branch") (("(") )(")") newline("\n") }("}") else("else")
    if("if") ident("other") {("{") newline("\n") ident("else_if_branch") (("(") )(")") newline("\n") }("}") else("else")
    {("{") newline("\n") ident("else_branch") (("(") )(")") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: if expression" =
  print_kinds {|const label = if flag { "yes" } else { "no" }
|};
  [%expect
    {|
    const("const") ident("label") =("=") if("if") ident("flag") {("{") string("\"yes\"") }("}") else("else") {("{")
    string("\"no\"") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: optional if binding" =
  print_kinds {|if (maybe) |value| {
    use(value)
} else {
    missing()
}
|};
  [%expect
    {|
    if("if") (("(") ident("maybe") )(")") |("|") ident("value") |("|") {("{") newline("\n") ident("use") (("(")
    ident("value") )(")") newline("\n") }("}") else("else") {("{") newline("\n") ident("missing") (("(") )(")")
    newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: switch literal cases" =
  print_kinds
    {|switch n {
    case 0 { return "zero" }
    case 0 => { return "zero arrow" }
    case "red" { return "red" }
    case true => { return "true" }
    else { return "other" }
}
|};
  [%expect
    {|
    switch("switch") ident("n") {("{") newline("\n") case("case") int("0") {("{") return("return") string("\"zero\"") }("}")
    newline("\n") case("case") int("0") =>("=>") {("{") return("return") string("\"zero arrow\"") }("}") newline("\n")
    case("case") string("\"red\"") {("{") return("return") string("\"red\"") }("}") newline("\n") case("case") true("true")
    =>("=>") {("{") return("return") string("\"true\"") }("}") newline("\n") else("else") {("{") return("return")
    string("\"other\"") }("}") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: switch range case" =
  print_kinds
    {|switch n {
    case 1..=9 { return "small" }
    case 10..99 { return "medium" }
    else => { return "large" }
}
|};
  [%expect
    {|
    switch("switch") ident("n") {("{") newline("\n") case("case") int("1") ..=("..=") int("9") {("{") return("return")
    string("\"small\"") }("}") newline("\n") case("case") int("10") ..("..") int("99") {("{") return("return")
    string("\"medium\"") }("}") newline("\n") else("else") =>("=>") {("{") return("return") string("\"large\"") }("}")
    newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: switch enum cases and wildcard" =
  print_kinds
    {|switch color {
    case Color.Red { return "red" }
    case Color.Green => { return "green" }
    case Color.Blue { return "blue" }
}
switch value {
    case _ => { return "wildcard" }
    else => { return "else" }
}
|};
  [%expect
    {|
    switch("switch") ident("color") {("{") newline("\n") case("case") ident("Color") .(".") ident("Red") {("{")
    return("return") string("\"red\"") }("}") newline("\n") case("case") ident("Color") .(".") ident("Green") =>("=>")
    {("{") return("return") string("\"green\"") }("}") newline("\n") case("case") ident("Color") .(".") ident("Blue") {("{")
    return("return") string("\"blue\"") }("}") newline("\n") }("}") newline("\n") switch("switch") ident("value") {("{")
    newline("\n") case("case") ident("_") =>("=>") {("{") return("return") string("\"wildcard\"") }("}") newline("\n")
    else("else") =>("=>") {("{") return("return") string("\"else\"") }("}") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: switch payload bindings" =
  print_kinds
    {|switch shape {
    case Shape.Circle => |radius| { use(radius) }
    case Shape.Rect => |w, h| { use(w + h) }
    case Shape.Empty { return }
}
|};
  [%expect
    {|
    switch("switch") ident("shape") {("{") newline("\n") case("case") ident("Shape") .(".") ident("Circle") =>("=>") |("|")
    ident("radius") |("|") {("{") ident("use") (("(") ident("radius") )(")") }("}") newline("\n") case("case")
    ident("Shape") .(".") ident("Rect") =>("=>") |("|") ident("w") ,(",") ident("h") |("|") {("{") ident("use") (("(")
    ident("w") +("+") ident("h") )(")") }("}") newline("\n") case("case") ident("Shape") .(".") ident("Empty") {("{")
    return("return") }("}") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: switch guard clause" =
  print_kinds
    {|switch n {
    case n if n > 0 => { return "positive" }
    case n if n < 0 { return "negative" }
    case _ => { return "zero" }
}
|};
  [%expect
    {|
    switch("switch") ident("n") {("{") newline("\n") case("case") ident("n") if("if") ident("n") >(">") int("0") =>("=>")
    {("{") return("return") string("\"positive\"") }("}") newline("\n") case("case") ident("n") if("if") ident("n") <("<")
    int("0") {("{") return("return") string("\"negative\"") }("}") newline("\n") case("case") ident("_") =>("=>") {("{")
    return("return") string("\"zero\"") }("}") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: for range loop" =
  print_kinds {|for i in 0..n {
    use(i)
}
for i in 0..=n {
    use(i)
}
|};
  [%expect
    {|
    for("for") ident("i") in("in") int("0") ..("..") ident("n") {("{") newline("\n") ident("use") (("(") ident("i") )(")")
    newline("\n") }("}") newline("\n") for("for") ident("i") in("in") int("0") ..=("..=") ident("n") {("{") newline("\n")
    ident("use") (("(") ident("i") )(")") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: for iterator loop" =
  print_kinds {|for item in collection {
    use(item)
}
|};
  [%expect
    {|
    for("for") ident("item") in("in") ident("collection") {("{") newline("\n") ident("use") (("(") ident("item") )(")")
    newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: while loop" =
  print_kinds
    {|while condition {
    body()
}
while (maybe) |value| {
    use(value)
}
while true {
    break
}
|};
  [%expect
    {|
    while("while") ident("condition") {("{") newline("\n") ident("body") (("(") )(")") newline("\n") }("}") newline("\n")
    while("while") (("(") ident("maybe") )(")") |("|") ident("value") |("|") {("{") newline("\n") ident("use") (("(")
    ident("value") )(")") newline("\n") }("}") newline("\n") while("while") true("true") {("{") newline("\n") break("break")
    newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: labeled loop and loop control" =
  print_kinds
    {|:outer while true {
    for item in items {
        if item == 0 {
            continue
        }
        if item < 0 {
            continue :outer
        }
        if item > 10 {
            break
        }
        if item == 10 {
            break :outer
        }
    }
    break result
}
|};
  [%expect
    {|
    :(":") ident("outer") while("while") true("true") {("{") newline("\n") for("for") ident("item") in("in") ident("items")
    {("{") newline("\n") if("if") ident("item") ==("==") int("0") {("{") newline("\n") continue("continue") newline("\n")
    }("}") newline("\n") if("if") ident("item") <("<") int("0") {("{") newline("\n") continue("continue") :(":")
    ident("outer") newline("\n") }("}") newline("\n") if("if") ident("item") >(">") int("10") {("{") newline("\n")
    break("break") newline("\n") }("}") newline("\n") if("if") ident("item") ==("==") int("10") {("{") newline("\n")
    break("break") :(":") ident("outer") newline("\n") }("}") newline("\n") }("}") newline("\n") break("break")
    ident("result") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: return statement" =
  print_kinds
    {|fn f(x: i32): i32 {
    if x == 0 {
        return
    }
    return x + 1
}
|};
  [%expect
    {|
    fn("fn") ident("f") (("(") ident("x") :(":") ident("i32") )(")") :(":") ident("i32") {("{") newline("\n") if("if")
    ident("x") ==("==") int("0") {("{") newline("\n") return("return") newline("\n") }("}") newline("\n") return("return")
    ident("x") +("+") int("1") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: defer and errdefer statements" =
  print_kinds
    {|const file = fs.open(path)?
defer file.close()
const buf = alloc.allocate(size)?
errdefer alloc.free(buf)
|};
  [%expect
    {|
    const("const") ident("file") =("=") ident("fs") .(".") ident("open") (("(") ident("path") )(")") ?("?") newline("\n")
    defer("defer") ident("file") .(".") ident("close") (("(") )(")") newline("\n") const("const") ident("buf") =("=")
    ident("alloc") .(".") ident("allocate") (("(") ident("size") )(")") ?("?") newline("\n") errdefer("errdefer")
    ident("alloc") .(".") ident("free") (("(") ident("buf") )(")") newline("\n") eof("")
    |}]

let%expect_test "unit: unreachable and panic statements" =
  print_kinds
    {|if impossible {
    unreachable
}
if broken {
    panic("invariant broken")
}
|};
  [%expect
    {|
    if("if") ident("impossible") {("{") newline("\n") ident("unreachable") newline("\n") }("}") newline("\n") if("if")
    ident("broken") {("{") newline("\n") ident("panic") (("(") string("\"invariant broken\"") )(")") newline("\n") }("}")
    newline("\n") eof("")
    |}]

let%expect_test "unit: assignment and compound assignment" =
  print_kinds
    {|var value = 1
value += 1
value -= 1
value *= 2
value /= 2
value %= 7
bits &= 0xFF
bits |= 0x0F
bits ^= 0x33
bits <<= 1
bits >>= 1
|};
  [%expect
    {|
    var("var") ident("value") =("=") int("1") newline("\n") ident("value") +=("+=") int("1") newline("\n") ident("value")
    -=("-=") int("1") newline("\n") ident("value") *=("*=") int("2") newline("\n") ident("value") /=("/=") int("2")
    newline("\n") ident("value") %=("%=") int("7") newline("\n") ident("bits") &=("&=") int("0xFF") newline("\n")
    ident("bits") |=("|=") int("0x0F") newline("\n") ident("bits") ^=("^=") int("0x33") newline("\n") ident("bits")
    <<=("<<=") int("1") newline("\n") ident("bits") >>=(">>=") int("1") newline("\n") eof("")
    |}]

let%expect_test "unit: wrapping and saturating assignment" =
  print_kinds
    {|var value = 0
value = value +% 1
value = value -% 1
value = value *% 2
value = value +| 1
value = value -| 1
value = value *| 2
|};
  [%expect
    {|
    var("var") ident("value") =("=") int("0") newline("\n") ident("value") =("=") ident("value") +%("+%") int("1")
    newline("\n") ident("value") =("=") ident("value") -%("-%") int("1") newline("\n") ident("value") =("=") ident("value")
    *%("*%") int("2") newline("\n") ident("value") =("=") ident("value") +|("+|") int("1") newline("\n") ident("value")
    =("=") ident("value") -|("-|") int("1") newline("\n") ident("value") =("=") ident("value") *|("*|") int("2")
    newline("\n") eof("")
    |}]

let%expect_test "unit: destructuring assignment" =
  print_kinds {|[a, b] = pair
Point { x, y } = p
|};
  [%expect
    {|
    [("[") ident("a") ,(",") ident("b") ]("]") =("=") ident("pair") newline("\n") ident("Point") {("{") ident("x") ,(",")
    ident("y") }("}") =("=") ident("p") newline("\n") eof("")
    |}]

let%expect_test "unit: unsafe block" =
  print_kinds {|unsafe {
    *ptr = value
    asm("nop")
    puts(message)
}
|};
  [%expect
    {|
    unsafe("unsafe") {("{") newline("\n") *("*") ident("ptr") =("=") ident("value") newline("\n") asm("asm") (("(")
    string("\"nop\"") )(")") newline("\n") ident("puts") (("(") ident("message") )(")") newline("\n") }("}") newline("\n")
    eof("")
    |}]

let%expect_test "unit: inline assembly statement" =
  print_kinds
    {|asm("nop")
asm("add {0}, {1}", [x, y] : outputs, "memory" : clobbers)
|};
  [%expect
    {|
    asm("asm") (("(") string("\"nop\"") )(")") newline("\n") asm("asm") (("(") string("\"add {0}, {1}\"") ,(",") [("[")
    ident("x") ,(",") ident("y") ]("]") :(":") ident("outputs") ,(",") string("\"memory\"") :(":") ident("clobbers") )(")")
    newline("\n") eof("")
    |}]

let%expect_test "unit: comptime block expression" =
  print_kinds
    {|const LIMIT = comptime {
    var n = 1
    while (n < 1000) n *= 2
    break n
}
|};
  [%expect
    {|
    const("const") ident("LIMIT") =("=") comptime("comptime") {("{") newline("\n") var("var") ident("n") =("=") int("1")
    newline("\n") while("while") (("(") ident("n") <("<") int("1000") )(")") ident("n") *=("*=") int("2") newline("\n")
    break("break") ident("n") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: comptime conditional compilation" =
  print_kinds
    {|comptime if (builtin.os == .linux) {
    const PLATFORM = "linux"
} else if (builtin.os == .macos) {
    const PLATFORM = "macos"
} else {
    const PLATFORM = "other"
}
|};
  [%expect
    {|
    comptime("comptime") if("if") (("(") ident("builtin") .(".") ident("os") ==("==") .(".") ident("linux") )(")") {("{")
    newline("\n") const("const") ident("PLATFORM") =("=") string("\"linux\"") newline("\n") }("}") else("else") if("if")
    (("(") ident("builtin") .(".") ident("os") ==("==") .(".") ident("macos") )(")") {("{") newline("\n") const("const")
    ident("PLATFORM") =("=") string("\"macos\"") newline("\n") }("}") else("else") {("{") newline("\n") const("const")
    ident("PLATFORM") =("=") string("\"other\"") newline("\n") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: error checking and narrowing" =
  print_kinds
    {|if @is_error(result) {
    switch result {
        case FileError.FileNotFound { return 1 }
        case _ { return 2 }
    }
} else {
    use(result)
}
|};
  [%expect
    {|
    if("if") intrinsic("@is_error") (("(") ident("result") )(")") {("{") newline("\n") switch("switch") ident("result")
    {("{") newline("\n") case("case") ident("FileError") .(".") ident("FileNotFound") {("{") return("return") int("1")
    }("}") newline("\n") case("case") ident("_") {("{") return("return") int("2") }("}") newline("\n") }("}") newline("\n")
    }("}") else("else") {("{") newline("\n") ident("use") (("(") ident("result") )(")") newline("\n") }("}") newline("\n")
    eof("")
    |}]

let%expect_test "unit: thread scope and spawn calls" =
  print_kinds
    {|thread.scope {
    handle = thread.spawn(fn(x: i32): i32 { return x }, [42])
    result = handle.join()?
    handle.detach()
}
|};
  [%expect
    {|
    ident("thread") .(".") ident("scope") {("{") newline("\n") ident("handle") =("=") ident("thread") .(".") ident("spawn")
    (("(") fn("fn") (("(") ident("x") :(":") ident("i32") )(")") :(":") ident("i32") {("{") return("return") ident("x")
    }("}") ,(",") [("[") int("42") ]("]") )(")") newline("\n") ident("result") =("=") ident("handle") .(".") ident("join")
    (("(") )(")") ?("?") newline("\n") ident("handle") .(".") ident("detach") (("(") )(")") newline("\n") }("}")
    newline("\n") eof("")
    |}]
