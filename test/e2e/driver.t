Driver CLI: va dump --ir spelling (docs) and va dump SOURCE both work,
--ir is rejected for other commands, missing files and bad programs
exit nonzero with diagnostics.

  $ cat > main.va <<'EOF'
  > fn main(): i32 { 42 }
  > EOF
  $ ../../src/main.exe dump --ir main.va
  fn main(): i32 {
  bb0 entry:
    %v0: i32 = const 42
    return %v0
  }
  $ ../../src/main.exe dump main.va --ir | head -1
  fn main(): i32 {
  $ ../../src/main.exe build --ir main.va; echo "exit=$?"
  error: --ir is only valid with va dump
  exit=1
  $ ../../src/main.exe run missing.va; echo "exit=$?"
  error: missing.va: No such file or directory
  exit=1
  $ echo 'fn main(): i32 { nope }' > bad.va
  $ ../../src/main.exe run bad.va; echo "exit=$?"
  error: error[E0200]: unresolved name `nope` (f0:17..21)
  exit=1
  $ ../../src/main.exe lex; echo "exit=$?"
  error: va lex requires a SOURCE file
  exit=1
