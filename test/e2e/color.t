Colored output: ANSI with --color=always, none with never/NO_COLOR/pipe/JSON.

  $ printf 'fn main(): i32 { x = 2\n return x }\n' > bad.va
  $ ../../src/main.exe check --color=always bad.va 2>&1 | grep -c "$(printf '\033')" || true
  5
  $ ../../src/main.exe check --color=never bad.va 2>&1 | grep -c "$(printf '\033')" || true
  0
  $ ../../src/main.exe check bad.va 2>&1 | grep -c "$(printf '\033')" || true
  0
  $ NO_COLOR=1 ../../src/main.exe check bad.va 2>&1 | grep -c "$(printf '\033')" || true
  0
  $ TERM=dumb ../../src/main.exe check bad.va 2>&1 | grep -c "$(printf '\033')" || true
  0
  $ ../../src/main.exe check --message-format=json --color=always bad.va 2>&1 | grep -c "$(printf '\033')" || true
  0
  $ ../../src/main.exe check --color=always bad.va 2>&1 | head -1 | sed 's/\x1b/E/g'
  E[1;31merrorE[0m[E[2mE0307E[0m]: `x` has not been declared. Write `const x = ...` for a value that never changes, or `var x = ...` if it changes
  $ printf 'fn helper(): i32 { return 1 }\nfn main(): i32 { return 0 }\n' > warn.va
  $ ../../src/main.exe check --color=always warn.va 2>&1 | head -1 | sed 's/\x1b/E/g'
  E[1;31merrorE[0m[E[2mW0001E[0m]: unused function `helper`
  $ ../../src/main.exe check -Werror warn.va 2>&1 | grep -c W0001
  1
  $ ../../src/main.exe check -q warn.va 2>&1; echo exit=$?
  error: lint diagnostics at deny or forbid level, or warnings promoted by -Werror
  exit=1
  $ ../../src/main.exe --color=always help | head -1 | sed 's/\x1b/E/g'
  E[1mvaE[0m — the VA compiler
  $ cat > cases.va <<'EOF2'
  > test "adds" {
  >     assert(1 + 1 == 2, "adds")
  > }
  > EOF2
  $ ../../src/main.exe test --color=always cases.va | sed 's/\x1b/E/g'
  E[1;32mokE[0m adds
  E[1m1 passed, 0 failedE[0m
  $ ../../src/main.exe test --json cases.va | sed 's/"duration_ms":[0-9.]*/"duration_ms":T/'
  {"name":"adds","status":"passed","duration_ms":T}
  {"passed":1,"failed":0}
