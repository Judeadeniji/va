Lex a source file and print tokens.

  $ cat > sample.va <<'EOF'
  > fn main(): i32 {
  >     const answer = 42
  >     return answer
  > }
  > EOF
  $ ../../src/main.exe lex sample.va
  fn("fn") f0:0..2
  ident("main") f0:3..7
  (("(") f0:7..8
  )(")") f0:8..9
  :(":") f0:9..10
  ident("i32") f0:11..14
  {("{") f0:15..16
  newline("\n") f0:16..17
  const("const") f0:21..26
  ident("answer") f0:27..33
  =("=") f0:34..35
  int("42") f0:36..38
  newline("\n") f0:38..39
  return("return") f0:43..49
  ident("answer") f0:50..56
  newline("\n") f0:56..57
  }("}") f0:57..58
  newline("\n") f0:58..59
  eof("") f0:59..59

Recover from lexical errors while still printing diagnostics.

  $ printf 'var x = "oops\n' > bad.va
  $ ../../src/main.exe lex bad.va 2>&1; echo "exit=$?"
  var("var") f0:0..3
  ident("x") f0:4..5
  =("=") f0:6..7
  newline("\n") f0:13..14
  eof("") f0:14..14
  error[E0103]: unterminated string literal
    --> bad.va:1:9
    |
  1 | var x = "oops
    |         ^
  exit=1

Missing source file is rejected.

  $ ../../src/main.exe lex 2>&1; echo "exit=$?"
  error: no va.toml found in this directory or any parent, so `va lex` has no package to select. Pass a path, for example `va lex main.va`, or create va.toml (see `va init`)
  exit=2

Build accepts a source path (Phase 4).

  $ ../../src/main.exe build sample.va; echo "exit=$?"
  exit=0
  $ ./sample; echo "run_exit=$?"
  run_exit=42
