open Va_base
open Test_lexer_syntax_support

let%expect_test "unit: keywords" =
  print_kinds
    "fn var const type struct enum pub return if else switch case for while \
     break continue defer errdefer true false null in is comptime extern asm \
     unsafe error";
  [%expect
    {|
    fn("fn") var("var") const("const") type("type") struct("struct") enum("enum") pub("pub") return("return") if("if")
    else("else") switch("switch") case("case") for("for") while("while") break("break") continue("continue") defer("defer")
    errdefer("errdefer") true("true") false("false") null("null") in("in") is("is") comptime("comptime") extern("extern")
    asm("asm") unsafe("unsafe") error("error") eof("")
    |}]

let%expect_test "unit: contextual and removed identifiers" =
  print_kinds
    "test bench try catch package let union import loop as distinct undefined \
     val orelse";
  [%expect
    {|
    ident("test") ident("bench") ident("try") ident("catch") ident("package") ident("let") ident("union") ident("import")
    ident("loop") ident("as") ident("distinct") ident("undefined") ident("val") ident("orelse") eof("")
    |}]

let%expect_test "unit: identifiers" =
  print_kinds "_ x x1 _x snake_case CamelCase SCREAMING_CASE a0";
  [%expect
    {|
    ident("_") ident("x") ident("x1") ident("_x") ident("snake_case") ident("CamelCase") ident("SCREAMING_CASE") ident("a0")
    eof("")
    |}]

let%expect_test "unit: leading shebang" =
  print_kinds "#!/usr/bin/env va\nfn main(): void {}\n";
  print_kinds "#!/usr/bin/env va\r\nvar x = 1";
  [%expect
    {|
    fn("fn") ident("main") (("(") )(")") :(":") ident("void") {("{") }("}") newline("\n") eof("")
    var("var") ident("x") =("=") int("1") eof("")
    |}]

let%expect_test "unit: line and block comments" =
  print_kinds
    {|// line
/* block /* nested */ done */
//// ordinary line comment
/**/
x
|};
  [%expect
    {| newline("\n") newline("\n") newline("\n") newline("\n") ident("x") newline("\n") eof("") |}]

let%expect_test "unit: line documentation comments" =
  print_kinds {|/// first line
/// second line
fn f() {}
|};
  [%expect
    {|
    line_doc("/// first line") newline("\n") line_doc("/// second line") newline("\n") fn("fn") ident("f") (("(") )(")")
    {("{") }("}") newline("\n") eof("")
    |}]

let%expect_test "unit: block documentation comments" =
  print_kinds
    {|/**
 * Block doc
 * @param {str} path
 * @returns {Config | error}
 * @type {u64}
 * @deprecated use load_config instead
 * @example
 *     c = load_config("va.toml")?
 * @see load_config
 */
var x = 1
|};
  [%expect
    {|
    block_doc("/**\n * Block doc\n * @param {str} path\n * @returns {Config | error}\n * @type {u64}\n * @deprecated use load_config instead\n * @example\n *     c = load_config(\"va.toml\")?\n * @see load_config\n */")
    newline("\n") var("var") ident("x") =("=") int("1") newline("\n") eof("")
    |}]

let%expect_test "unit: integer literals" =
  print_kinds "0 123 08 0xFF 0x1a_2B 0o755 0b1010 1_000_000 1_0_0";
  [%expect
    {|
    int("0") int("123") int("08") int("0xFF") int("0x1a_2B") int("0o755") int("0b1010") int("1_000_000") int("1_0_0")
    eof("")
    |}]

let%expect_test "unit: float literals" =
  print_kinds "1.0 0.5 1e9 1.5e-3 2E+4 0x1p3 0x1.8P-2 0xAp-1";
  [%expect
    {|
    float("1.0") float("0.5") float("1e9") float("1.5e-3") float("2E+4") float("0x1p3") float("0x1.8P-2") float("0xAp-1")
    eof("")
    |}]

let%expect_test "unit: string literals and escapes" =
  print_kinds
    {|"line\n tab\t quote\" backslash\\ nul\0 hex\x41 unicode\u{1F600}"|};
  [%expect
    {| string("\"line\\n tab\\t quote\\\" backslash\\\\ nul\\0 hex\\x41 unicode\\u{1F600}\"") eof("") |}]

let%expect_test "unit: raw string literals" =
  print_kinds {|r"no \escapes, even \n stays raw"|};
  [%expect {| raw_string("r\"no \\escapes, even \\n stays raw\"") eof("") |}]

let%expect_test "unit: fenced string literals" =
  print_kinds {|```
line 1
  line 2 with ` and ``
```|};
  [%expect
    {| fenced_string("```\nline 1\n  line 2 with ` and ``\n```") eof("") |}]

let%expect_test "unit: character literals" =
  print_kinds {|'a' '\n' '\'' '\u{1F600}' 'é'|};
  [%expect
    {| char("'a'") char("'\\n'") char("'\\''") char("'\\u{1F600}'") char("'\195\169'") eof("") |}]

let%expect_test "unit: attribute syntax" =
  print_kinds
    {|#[c] #[packed] #[align(16)] #[allow(unused)] #[callconv("sysv64")] #[tag("slow")] #[deprecated("use newer_fn")] #[max_stack(64)] #[inline(always)] #[thread_local]|};
  [%expect
    {|
    #[("#[") ident("c") ]("]") #[("#[") ident("packed") ]("]") #[("#[") ident("align") (("(") int("16") )(")") ]("]")
    #[("#[") ident("allow") (("(") ident("unused") )(")") ]("]") #[("#[") ident("callconv") (("(") string("\"sysv64\"")
    )(")") ]("]") #[("#[") ident("tag") (("(") string("\"slow\"") )(")") ]("]") #[("#[") ident("deprecated") (("(")
    string("\"use newer_fn\"") )(")") ]("]") #[("#[") ident("max_stack") (("(") int("64") )(")") ]("]") #[("#[")
    ident("inline") (("(") ident("always") )(")") ]("]") #[("#[") ident("thread_local") ]("]") eof("")
    |}]

let%expect_test "unit: intrinsic syntax" =
  print_kinds
    {|@size_of(u32) @align_of(u32) @offset_of(Buffer, len) @int_cast(x) @truncate(x) @bit_cast(x) @ptr_cast(p) @align_cast(p) @byte_swap(x) @clz(x) @ctz(x) @pop_count(x) @rotate_left(x, n) @rotate_right(x, n) @volatile_load(p) @volatile_store(p, v) @unaligned_load(p) @unaligned_store(p, v) @type_info(u32) @is_error(x) @import("memory") @unchecked_index(s, i) @atomic_lock_free(u32)|};
  [%expect
    {|
    intrinsic("@size_of") (("(") ident("u32") )(")") intrinsic("@align_of") (("(") ident("u32") )(")")
    intrinsic("@offset_of") (("(") ident("Buffer") ,(",") ident("len") )(")") intrinsic("@int_cast") (("(") ident("x")
    )(")") intrinsic("@truncate") (("(") ident("x") )(")") intrinsic("@bit_cast") (("(") ident("x") )(")")
    intrinsic("@ptr_cast") (("(") ident("p") )(")") intrinsic("@align_cast") (("(") ident("p") )(")")
    intrinsic("@byte_swap") (("(") ident("x") )(")") intrinsic("@clz") (("(") ident("x") )(")") intrinsic("@ctz") (("(")
    ident("x") )(")") intrinsic("@pop_count") (("(") ident("x") )(")") intrinsic("@rotate_left") (("(") ident("x") ,(",")
    ident("n") )(")") intrinsic("@rotate_right") (("(") ident("x") ,(",") ident("n") )(")") intrinsic("@volatile_load")
    (("(") ident("p") )(")") intrinsic("@volatile_store") (("(") ident("p") ,(",") ident("v") )(")")
    intrinsic("@unaligned_load") (("(") ident("p") )(")") intrinsic("@unaligned_store") (("(") ident("p") ,(",") ident("v")
    )(")") intrinsic("@type_info") (("(") ident("u32") )(")") intrinsic("@is_error") (("(") ident("x") )(")")
    intrinsic("@import") (("(") string("\"memory\"") )(")") intrinsic("@unchecked_index") (("(") ident("s") ,(",")
    ident("i") )(")") intrinsic("@atomic_lock_free") (("(") ident("u32") )(")") eof("")
    |}]

let%expect_test "unit: grouping and separators" =
  print_kinds "( ) [ ] { } , : .";
  [%expect
    {| (("(") )(")") [("[") ]("]") {("{") }("}") ,(",") :(":") .(".") eof("") |}]

let%expect_test "unit: arithmetic and bitwise operators" =
  print_kinds "+ - * / % & | ^ ~ ! << >>";
  [%expect
    {| +("+") -("-") *("*") /("/") %("%") &("&") |("|") ^("^") ~("~") !("!") <<("<<") >>(">>") eof("") |}]

let%expect_test "unit: comparison and logical operators" =
  print_kinds "== != < <= > >= && ||";
  [%expect
    {| ==("==") !=("!=") <("<") <=("<=") >(">") >=(">=") &&("&&") ||("||") eof("") |}]

let%expect_test "unit: assignment operators" =
  print_kinds "= += -= *= /= %= &= |= ^= <<= >>=";
  [%expect
    {| =("=") +=("+=") -=("-=") *=("*=") /=("/=") %=("%=") &=("&=") |=("|=") ^=("^=") <<=("<<=") >>=(">>=") eof("") |}]

let%expect_test "unit: wrapping and saturating operators" =
  print_kinds "+% -% *% +| -| *|";
  [%expect {| +%("+%") -%("-%") *%("*%") +|("+|") -|("-|") *|("*|") eof("") |}]

let%expect_test "unit: range, optional, and arrow punctuation" =
  print_kinds "? .? .. ..= ... -> =>";
  [%expect
    {| ?("?") .?(".?") ..("..") ..=("..=") ...("...") ->("->") =>("=>") eof("") |}]

let%expect_test "unit: CRLF normalization" =
  print_kinds "a\r\nb\n";
  [%expect {| ident("a") newline("\n") ident("b") newline("\n") eof("") |}]
