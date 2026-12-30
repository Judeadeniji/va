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
  arch: X
  os: X
  abi: X
  optimize: X
  cpu: X
  linkage: X
  libc: X
  $ ../../src/main.exe targets | head -3
  x86_64-linux-none (abi: none, optimize: debug)
  x86_64-linux-gnu (abi: gnu, optimize: debug)
  x86_64-linux-musl (abi: musl, optimize: debug)
  $ ../../src/main.exe version
  va 0.1.0
  $ ../../src/main.exe biuld >/dev/null 2>err.txt; echo exit=$?; cat err.txt
  exit=2
  error: unknown command `biuld`. Did you mean `build`?
  Try `va help` for the list of commands.
  $ printf 'fn main(): i32 {\n return 42\n}\n' > prog.va
  $ ../../src/main.exe dump --llvm -o prog.ll prog.va && ../../src/main.exe dump --asm -o prog.s prog.va && ls prog.ll prog.s
  prog.ll
  prog.s
  $ ../../src/main.exe build --color=on prog.va && ./prog; echo exit=$?
  exit=42
  $ ../../src/main.exe --color=off check prog.va; echo exit=$?
  exit=0
