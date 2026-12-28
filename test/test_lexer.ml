open Va_base

let target = Test_harness.default_target

let tokens_exn source =
  match Va_syntax.Lexer.tokenize target source with
  | Ok tokens -> tokens
  | Error diags ->
      failwith (String.concat "; " (List.map Diagnostic.show diags))

let print_tokens source =
  List.iter
    (fun tok -> print_endline (Va_syntax.Token.show tok))
    (tokens_exn source)

let print_kinds source =
  List.iter
    (fun (tok : Va_syntax.Token.t) ->
      Printf.printf "%s(%S)\n"
        (Va_syntax.Token.kind_to_string tok.kind)
        tok.lexeme)
    (tokens_exn source)

let print_recover source =
  let out = Va_syntax.Lexer.tokenize_recover target source in
  List.iter (fun tok -> print_endline (Va_syntax.Token.show tok)) out.tokens;
  List.iter (fun diag -> print_endline (Diagnostic.show diag)) out.diagnostics

let%expect_test "keywords and contextual identifiers" =
  print_kinds
    "fn var const type struct enum pub return if else switch case for while \
     break continue defer errdefer true false null in is comptime extern asm \
     unsafe error test bench try catch package let union import loop as \
     distinct undefined orelse _ _x x1";
  [%expect
    {|
    fn("fn")
    var("var")
    const("const")
    type("type")
    struct("struct")
    enum("enum")
    pub("pub")
    return("return")
    if("if")
    else("else")
    switch("switch")
    case("case")
    for("for")
    while("while")
    break("break")
    continue("continue")
    defer("defer")
    errdefer("errdefer")
    true("true")
    false("false")
    null("null")
    in("in")
    is("is")
    comptime("comptime")
    extern("extern")
    asm("asm")
    unsafe("unsafe")
    error("error")
    ident("test")
    ident("bench")
    ident("try")
    ident("catch")
    ident("package")
    ident("let")
    ident("union")
    ident("import")
    ident("loop")
    ident("as")
    ident("distinct")
    ident("undefined")
    ident("orelse")
    ident("_")
    ident("_x")
    ident("x1")
    eof("")
    |}]

let%expect_test "numeric literals" =
  print_kinds
    "123 0xFF 0o755 0b1010 1_000_000 1.0 1e9 1.5e-3 0x1p3 0x1.8P-2 08 1_0_0 \
     0xff_ff 1..10 1..=10";
  [%expect
    {|
    int("123")
    int("0xFF")
    int("0o755")
    int("0b1010")
    int("1_000_000")
    float("1.0")
    float("1e9")
    float("1.5e-3")
    float("0x1p3")
    float("0x1.8P-2")
    int("08")
    int("1_0_0")
    int("0xff_ff")
    int("1")
    ..("..")
    int("10")
    int("1")
    ..=("..=")
    int("10")
    eof("")
    |}]

let%expect_test "string raw fenced and char literals" =
  print_tokens
    {|"text\n" r"no \escapes" 'a' '\n' '\u{1F600}' "\x41\u{1F600}\0\\\""|};
  print_tokens "```\nline 1\r\n  line 2\n  ```";
  [%expect
    {|
    string("\"text\\n\"") f0:0..8
    raw_string("r\"no \\escapes\"") f0:9..23
    char("'a'") f0:24..27
    char("'\\n'") f0:28..32
    char("'\\u{1F600}'") f0:33..44
    string("\"\\x41\\u{1F600}\\0\\\\\\\"\"") f0:45..66
    eof("") f0:66..66
    fenced_string("```\nline 1\n  line 2\n  ```") f0:0..26
    eof("") f0:26..26
    |}]

let%expect_test "attributes and intrinsics" =
  print_tokens {|#[align(16)] @is_error(x) @import("memory") @int_cast @_foo|};
  [%expect
    {|
    #[("#[") f0:0..2
    ident("align") f0:2..7
    (("(") f0:7..8
    int("16") f0:8..10
    )(")") f0:10..11
    ]("]") f0:11..12
    intrinsic("@is_error") f0:13..22
    (("(") f0:22..23
    ident("x") f0:23..24
    )(")") f0:24..25
    intrinsic("@import") f0:26..33
    (("(") f0:33..34
    string("\"memory\"") f0:34..42
    )(")") f0:42..43
    intrinsic("@int_cast") f0:44..53
    intrinsic("@_foo") f0:54..59
    eof("") f0:59..59
    |}]

let%expect_test "operators" =
  print_kinds
    "( ) [ ] { } , : . .? ? => .. ..= ... + - * / % & | ^ ~ ! << >> && || = == \
     != < <= > >= += -= *= /= %= &= |= ^= <<= >>= +% -% *% +| -| *|";
  [%expect
    {|
    (("(")
    )(")")
    [("[")
    ]("]")
    {("{")
    }("}")
    ,(",")
    :(":")
    .(".")
    .?(".?")
    ?("?")
    =>("=>")
    ..("..")
    ..=("..=")
    ...("...")
    +("+")
    -("-")
    *("*")
    /("/")
    %("%")
    &("&")
    |("|")
    ^("^")
    ~("~")
    !("!")
    <<("<<")
    >>(">>")
    &&("&&")
    ||("||")
    =("=")
    ==("==")
    !=("!=")
    <("<")
    <=("<=")
    >(">")
    >=(">=")
    +=("+=")
    -=("-=")
    *=("*=")
    /=("/=")
    %=("%=")
    &=("&=")
    |=("|=")
    ^=("^=")
    <<=("<<=")
    >>=(">>=")
    +%("+%")
    -%("-%")
    *%("*%")
    +|("+|")
    -|("-|")
    *|("*|")
    eof("")
    |}]

let%expect_test "optional unwrap token" =
  print_kinds "x.? a.?b . ? .? ..?";
  [%expect
    {|
    ident("x")
    .?(".?")
    ident("a")
    .?(".?")
    ident("b")
    .(".")
    ?("?")
    .?(".?")
    ..("..")
    ?("?")
    eof("")
    |}]

let%expect_test "leading shebang" =
  print_tokens "#!/usr/bin/env va\nfn main() {}\n";
  print_tokens "#!/usr/bin/env va\r\nvar x = 1";
  print_tokens "#!\n";
  print_recover "x\n#!bad";
  print_recover "#!/bin/va\rid";
  [%expect
    {|
    fn("fn") f0:18..20
    ident("main") f0:21..25
    (("(") f0:25..26
    )(")") f0:26..27
    {("{") f0:28..29
    }("}") f0:29..30
    newline("\n") f0:30..31
    eof("") f0:31..31
    var("var") f0:19..22
    ident("x") f0:23..24
    =("=") f0:25..26
    int("1") f0:27..28
    eof("") f0:28..28
    eof("") f0:3..3
    ident("x") f0:0..1
    newline("\n") f0:1..2
    !("!") f0:3..4
    ident("bad") f0:4..7
    eof("") f0:7..7
    error[E0101]: expected '[' after '#' (f0:2..3)
    ident("id") f0:10..12
    eof("") f0:12..12
    error[E0101]: carriage return must be followed by line feed (f0:9..10)
    |}]

let%expect_test "doc comments are preserved" =
  print_tokens
    {|/// line one
//// not a doc
/**/
/// line two
fn f() {}

/**
 * Block doc
 */
var x = 1|};
  print_tokens "/** crlf\r\n * body\r\n */\r\nfn g() {}";
  print_tokens "/** outer /* inner */ done */";
  [%expect
    {|
    line_doc("/// line one") f0:0..12
    newline("\n") f0:12..13
    newline("\n") f0:27..28
    newline("\n") f0:32..33
    line_doc("/// line two") f0:33..45
    newline("\n") f0:45..46
    fn("fn") f0:46..48
    ident("f") f0:49..50
    (("(") f0:50..51
    )(")") f0:51..52
    {("{") f0:53..54
    }("}") f0:54..55
    newline("\n") f0:55..56
    newline("\n") f0:56..57
    block_doc("/**\n * Block doc\n */") f0:57..77
    newline("\n") f0:77..78
    var("var") f0:78..81
    ident("x") f0:82..83
    =("=") f0:84..85
    int("1") f0:86..87
    eof("") f0:87..87
    block_doc("/** crlf\n * body\n */") f0:0..22
    newline("\n") f0:22..24
    fn("fn") f0:24..26
    ident("g") f0:27..28
    (("(") f0:28..29
    )(")") f0:29..30
    {("{") f0:31..32
    }("}") f0:32..33
    eof("") f0:33..33
    block_doc("/** outer /* inner */ done */") f0:0..29
    eof("") f0:29..29
    |}]

let%expect_test "comments and CRLF" =
  print_tokens
    {|// line
/* outer /* inner */ still */
a /// doc
/** jsdoc
 * body
 */
b|};
  print_tokens "a\r\nb\r\n";
  [%expect
    {|
    newline("\n") f0:7..8
    newline("\n") f0:37..38
    ident("a") f0:38..39
    line_doc("/// doc") f0:40..47
    newline("\n") f0:47..48
    block_doc("/** jsdoc\n * body\n */") f0:48..69
    newline("\n") f0:69..70
    ident("b") f0:70..71
    eof("") f0:71..71
    ident("a") f0:0..1
    newline("\n") f0:1..3
    ident("b") f0:3..4
    newline("\n") f0:4..6
    eof("") f0:6..6
    |}]

let%expect_test "recovers and reports multiple errors" =
  print_recover "var a = 1; var b @ 2\n\"bad\\q\" 0o8 'ab' x";
  let show_diags source =
    match Va_syntax.Lexer.tokenize target source with
    | Ok _ -> print_endline "ok"
    | Error diags ->
        List.iter (fun diag -> print_endline (Diagnostic.show diag)) diags
  in
  show_diags "x; y; z;";
  show_diags "\xFFx\xFE";
  show_diags "\"unterminated\nnext;";
  [%expect
    {|
    var("var") f0:0..3
    ident("a") f0:4..5
    =("=") f0:6..7
    int("1") f0:8..9
    var("var") f0:11..14
    ident("b") f0:15..16
    int("2") f0:19..20
    newline("\n") f0:20..21
    ident("x") f0:38..39
    eof("") f0:39..39
    error[E0101]: semicolons are not used in VA. End each statement with a newline instead (f0:9..10)
    error[E0107]: expected an intrinsic name after '@' (f0:17..18)
    error[E0104]: invalid escape sequence \q (f0:25..27)
    error[E0105]: invalid digit in octal literal (f0:29..32)
    error[E0106]: character literal must contain exactly one Unicode scalar value (f0:33..36)
    error[E0101]: semicolons are not used in VA. End each statement with a newline instead (f0:1..2)
    error[E0101]: semicolons are not used in VA. End each statement with a newline instead (f0:4..5)
    error[E0101]: semicolons are not used in VA. End each statement with a newline instead (f0:7..8)
    error[E0100]: invalid UTF-8 sequence (f0:0..1)
    error[E0100]: invalid UTF-8 sequence (f0:2..3)
    error[E0103]: unterminated string literal (f0:0..1)
    error[E0101]: semicolons are not used in VA. End each statement with a newline instead (f0:18..19)
    |}]

let%expect_test "lexer diagnostics" =
  List.iter
    (fun source ->
      Printf.printf "%S: " source;
      match Va_syntax.Lexer.tokenize target source with
      | Ok _ -> print_endline "ok"
      | Error diags ->
          print_endline (String.concat "; " (List.map Diagnostic.show diags)))
    [
      ";";
      "x;";
      "\xFF";
      "\xEF\xBB\xBFfn";
      "/* x";
      "/** doc";
      "\"abc";
      "r\"abc";
      "```\nabc";
      "\"\\q\"";
      "''";
      "'ab'";
      {|'\u{110000}'|};
      "0o8";
      "0b102";
      "0x";
      "1_";
      "1abc";
      "0x1.8";
      "#";
      "@";
      "`";
      "x\ry";
      "\"\\u{}\"";
      "\"\\u{110000}\"";
    ];
  [%expect
    {|
    ";": error[E0101]: semicolons are not used in VA. End each statement with a newline instead (f0:0..1)
    "x;": error[E0101]: semicolons are not used in VA. End each statement with a newline instead (f0:1..2)
    "\255": error[E0100]: invalid UTF-8 sequence (f0:0..1)
    "\239\187\191fn": error[E0101]: byte-order mark is not allowed (f0:0..3)
    "/* x": error[E0102]: unterminated block comment (f0:0..2)
    "/** doc": error[E0102]: unterminated documentation comment (f0:0..2)
    "\"abc": error[E0103]: unterminated string literal (f0:0..1)
    "r\"abc": error[E0103]: unterminated raw string literal (f0:0..2)
    "```\nabc": error[E0103]: unterminated fenced string literal (f0:0..3)
    "\"\\q\"": error[E0104]: invalid escape sequence \q (f0:1..3)
    "''": error[E0106]: empty character literal (f0:0..2)
    "'ab'": error[E0106]: character literal must contain exactly one Unicode scalar value (f0:0..3)
    "'\\u{110000}'": error[E0104]: Unicode escape is not a valid scalar value (f0:1..11)
    "0o8": error[E0105]: invalid digit in octal literal (f0:0..3)
    "0b102": error[E0105]: invalid digit in binary literal (f0:0..5)
    "0x": error[E0105]: expected at least one hexadecimal digit (f0:0..2)
    "1_": error[E0105]: invalid underscore in numeric literal (f0:0..2)
    "1abc": error[E0105]: invalid suffix on numeric literal (f0:0..2)
    "0x1.8": error[E0105]: hexadecimal float requires a p exponent (f0:0..5)
    "#": error[E0101]: expected '[' after '#' (f0:0..1)
    "@": error[E0107]: expected an intrinsic name after '@' (f0:0..1)
    "`": error[E0101]: expected three backticks to open a fenced string (f0:0..1)
    "x\ry": error[E0101]: carriage return must be followed by line feed (f0:1..2)
    "\"\\u{}\"": error[E0104]: Unicode escape requires 1 to 6 hexadecimal digits (f0:1..5)
    "\"\\u{110000}\"": error[E0104]: Unicode escape is not a valid scalar value (f0:1..11)
    |}]
