Grouped help, subcommand help for every command, env/targets/version, emit flags.

  $ ../../src/main.exe | grep -E '^(Project|Compile|Source tools|Packages|Meta):'
  Project:
  Compile:
  Source tools:
  Packages:
  Meta:
  $ for c in build run check test bench fmt fix lint doc new init dump lex explain lsp add remove update publish completions env targets help version; do ../../src/main.exe help $c >/dev/null && ../../src/main.exe $c --help >/dev/null && ../../src/main.exe $c -h >/dev/null && echo "$c ok" || echo "$c FAIL"; done
  build ok
  run ok
  check ok
  test ok
  bench ok
  fmt ok
  fix ok
  lint ok
  doc ok
  new ok
  init ok
  dump ok
  lex ok
  explain ok
  lsp ok
  add ok
  remove ok
  update ok
  publish ok
  completions ok
  env ok
  targets ok
  help ok
  version ok
  $ ../../src/main.exe env | sed 's|: .*|: X|'
  version: X
  lib: X
  std: X
  cache: X
  target: X
  $ ../../src/main.exe targets | head -3
  x86_64-linux
  x86_64-macos
  x86_64-windows
  $ ../../src/main.exe version
  va 0.1.0
  $ ../../src/main.exe biuld >/dev/null 2>err.txt; echo exit=$?; cat err.txt
  exit=2
  error: unknown command `biuld`. Did you mean `build`?
  Try `va help` for the list of commands.
  $ printf 'fn main(): i32 {\n return 42\n}\n' > prog.va
  $ ../../src/main.exe build --emit-asm --emit-llvm-ir --emit-docs --no-emit-bin prog.va && ls prog.ll prog.md prog.s
  prog.ll
  prog.md
  prog.s
  $ ../../src/main.exe build --color=on prog.va && ./prog; echo exit=$?
  exit=42
  $ ../../src/main.exe --color=off check prog.va; echo exit=$?
  exit=0
