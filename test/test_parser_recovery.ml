(* Malformed-input recovery: multiple span-accurate diagnostics, no crash,
   and later declarations still parse (roadmap Phase 1 exit gate). *)

let%expect_test "generics are rejected with a clear diagnostic" =
  Test_harness.print_parse_errors "fn id<T>(x: T): T { x }\n";
  Test_harness.print_parse_errors "struct Box<T> { value: T }\n";
  Test_harness.print_parse_errors "type Pair = Map<str, i32>\n";
  Test_harness.print_parse_errors
    "fn max(comptime T: type, a: T): T { return a }\n";
  [%expect
    {|
    E0110: generic types like `Box<T>` are not supported: a function cannot take type parameters
    E0110: generic types like `Box<T>` are not supported: a struct cannot take type parameters
    E0110: generic types like `Box<T>` are not supported: a type cannot take type parameters
    E0322: `comptime T: type` does not need the `comptime` keyword: a `type` is always known at compile time. Write `T: type` instead
    |}]

let%expect_test "removed keywords get migration hints" =
  Test_harness.print_parse_errors "let x = 1\n";
  Test_harness.print_parse_errors "import \"mem\"\n";
  Test_harness.print_parse_errors "fn f(): void {\n    loop {\n    }\n}\n";
  [%expect
    {|
    E0115: `let` is not VA syntax. Write `const x = 42` for a value that never changes, or `var x = 42` if it changes
    E0115: `import` is not VA syntax. Write `const name = @import("path")`
    E0115: `loop` is not VA syntax. Write `while true { ... }`
    |}]

let%expect_test "multiple errors, later items still parse" =
  let source =
    {|fn broken(: i32 {
    x =
}
fn good(): i32 { return 42 }
struct Also {
    field i32
}
fn also_good(): i32 { return 1 }
|}
  in
  Test_harness.print_parse_errors source;
  let file, _diags =
    Va_syntax.Parser.parse_file_recover Test_harness.default_target source
  in
  print_endline (Va_syntax.Ast_pp.file_to_string file);
  [%expect
    {|
    E0109: expected a parameter, found `:`
    E0108: expected a parameter name, found `:`
    E0108: expected `,` or `)` in parameter list, found `{`
    E0108: expected `{`, found identifier `x`
    E0112: expected end of line after declaration, found identifier `x`
    E0113: expected a declaration here (a function, type, or binding), found `}`. Statements belong inside a function, for example `fn main() { ... }`
    E0108: expected `:` after field name, found identifier `i32`
    (fn private broken (sig (param <missing> (ty-name i32)) (ret)) (block))
    (item-invalid)
    (fn private good (sig (ret (ty-name i32))) (block (return (literal 42))))
    (struct private Also (field field (ty-name i32)))
    (fn private also_good (sig (ret (ty-name i32))) (block (return (literal 1))))
    |}]

let%expect_test "non-associative operators" =
  Test_harness.print_parse_errors "fn f(): bool { return a < b < c }\n";
  Test_harness.print_parse_errors "fn f(): void { x = 0..n..m }\n";
  [%expect
    {|
    E0111: this operator is non-associative; parenthesise to make the grouping explicit
    E0111: this operator is non-associative; parenthesise to make the grouping explicit
    |}]

let%expect_test "statement termination and top level" =
  Test_harness.print_parse_errors "fn f(): void { x = 1 y = 2 }\n";
  Test_harness.print_parse_errors "x = 1\ny = 2\n";
  Test_harness.print_parse_errors "println(\"hi\")\n";
  [%expect
    {|
    E0112: expected end of line after statement (statements end at newlines; there are no semicolons), found identifier `y`
    E0120: declarations need `const` or `var`: write `const x = ...` for a value that never changes, or `var x = ...` if it changes. Bare `x = ...` only reassigns an existing `var`
    E0120: declarations need `const` or `var`: write `const y = ...` for a value that never changes, or `var y = ...` if it changes. Bare `y = ...` only reassigns an existing `var`
    E0113: statements cannot live at the top level of a file. Put this inside a function, for example `fn main() { ... }`
    |}]

let%expect_test "missing pieces" =
  Test_harness.print_parse_errors "fn f(x i32): i32 { return x }\n";
  Test_harness.print_parse_errors "struct S { x: }\n";
  Test_harness.print_parse_errors "fn f(): void { if true x = 1 }\n";
  Test_harness.print_parse_errors "var x\n";
  Test_harness.print_parse_errors "const x: i32\n";
  Test_harness.print_parse_errors
    "fn f(): void { switch n { case Shape.Circle |r| { use(r) } } }\n";
  [%expect
    {|
    E0108: parameters require a type annotation: `name: Type`
    E0108: expected `,` or `)` in parameter list, found identifier `i32`
    E0108: expected `{`, found `}`
    E0112: expected end of line after declaration, found `}`
    E0113: expected a declaration here (a function, type, or binding), found `}`. Statements belong inside a function, for example `fn main() { ... }`
    E0109: expected a type, found `}`
    E0108: expected `{`, found identifier `x`
    E0112: expected end of line after statement (statements end at newlines; there are no semicolons), found identifier `x`
    E0120: a `var` binding without an initializer requires a type annotation and is zero-initialised: `var x: i32`
    E0120: immutable bindings require an initializer; only `var name: T` may omit one
    E0118: payload bindings require `=>`: `case Shape.Circle => |r| { ... }`
    |}]

let%expect_test "garbage does not crash" =
  List.iter Test_harness.print_parse_errors
    [
      "}}}";
      "fn fn fn";
      "@@@";
      "struct { { {";
      "fn f( { [ (";
      "\"unterminated";
      "enum(error) { }";
      "x = = =";
    ];
  [%expect
    {|
    E0113: expected a declaration here (a function, type, or binding), found `}`. Statements belong inside a function, for example `fn main() { ... }`
    E0113: expected a declaration here (a function, type, or binding), found `}`. Statements belong inside a function, for example `fn main() { ... }`
    E0113: expected a declaration here (a function, type, or binding), found `}`. Statements belong inside a function, for example `fn main() { ... }`
    E0108: expected a function name, found keyword `fn`
    E0108: expected `(` before parameters, found keyword `fn`
    E0109: expected a parameter, found keyword `fn`
    E0108: expected a parameter name, found keyword `fn`
    E0108: parameters require a type annotation: `name: Type`
    E0108: expected `,` or `)` in parameter list, found keyword `fn`
    E0108: expected `{`, found end of file
    E0107: expected an intrinsic name after '@'
    E0107: expected an intrinsic name after '@'
    E0107: expected an intrinsic name after '@'
    E0108: expected a struct name, found `{`
    E0108: expected a field name, found `{`
    E0108: expected `:` after field name, found `{`
    E0108: expected a field name, found `{`
    E0108: expected `:` after field name, found `{`
    E0108: expected `}` after record type, found end of file
    E0108: expected `}` after record type, found end of file
    E0108: expected `}` after struct fields, found end of file
    E0109: expected a parameter, found `{`
    E0108: expected a parameter name, found `{`
    E0108: parameters require a type annotation: `name: Type`
    E0108: expected `,` or `)` in parameter list, found `{`
    E0108: expected `{`, found end of file
    E0103: unterminated string literal
    E0108: expected an enum name, found `{`
    E0120: declarations need `const` or `var`: write `const x = ...` for a value that never changes, or `var x = ...` if it changes. Bare `x = ...` only reassigns an existing `var`
    E0109: expected an expression, found `=`
    E0112: expected end of line after declaration, found `=`
    |}]

let%expect_test "more generics and termination regressions" =
  Test_harness.print_parse_errors "enum Option<T> { Some(T), None }\n";
  Test_harness.print_parse_errors
    "var zeroed: u32\ncomptime const LIMIT: i32 = 100\n";
  Test_harness.print_parse_errors
    "extern \"c\" fn puts(s: [*:0]u8): i32\n\
     extern \"c\" fn exit(code: i32): void\n";
  [%expect
    {|
    E0110: generic types like `Box<T>` are not supported: an enum cannot take type parameters
    E0108: expected `:` after payload field name, found `)`
    ok
    ok
    |}]
