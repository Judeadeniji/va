Driver CLI: va dump --ir spelling (docs) and va dump SOURCE both work,
--ir is rejected for other commands, missing files and bad programs
exit nonzero with diagnostics.

  $ cat > main.va <<'EOF'
  > fn main(): i32 { return 42 }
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
  error: option --ir does not apply to `va build`. Try `va help build`
  Try `va help` for the list of commands.
  exit=2
  $ ../../src/main.exe run missing.va; echo "exit=$?"
  error: missing.va: No such file or directory
  exit=1
  $ echo 'fn main(): i32 { return nope }' > bad.va
  $ ../../src/main.exe run bad.va; echo "exit=$?"
  error[E0200]: `nope` is not defined here. Check the spelling, or declare it before this point
    --> bad.va:1:25
    |
  1 | fn main(): i32 { return nope }
    |                         ^^^^
  exit=1
  $ ../../src/main.exe lex; echo "exit=$?"
  error: `va lex` needs FILE.
  Usage: va lex <FILE>
  Example: va lex main.va
  Try `va help` for the list of commands.
  exit=2

Diagnostics render with snippet and caret (D-DIA-1), JSON on request
(D-DIA-4), va check typechecks without main, va explain uses registry
(D-DIA-2):

  $ cat > bad.va <<'EOF'
  > fn main(): i32 {
  >     const count: u32 = "hello"
  >     return count
  > }
  > EOF
  $ ../../src/main.exe check bad.va 2>&1 | head -12
  error[E0300]: binding: expected u32, found str. These are different types and VA does not convert between them automatically
    --> bad.va:2:24
    |
  2 |     const count: u32 = "hello"
    |                        ^^^^^^^
  error[E0300]: return value: expected i32, found u32. VA does not convert types automatically; convert explicitly, for example `i32(value)`, if that is what you meant
    --> bad.va:3:12
    |
  3 |     return count
    |            ^^^^^
  $ ../../src/main.exe --message-format=json check bad.va 2>&1 | head -1
  {"schema":1,"severity":"error","code":"E0300","message":"binding: expected u32, found str. These are different types and VA does not convert between them automatically","spans":[{"file":"bad.va","is_primary":true,"start":40,"end":47,"line":2,"column":24,"end_line":2,"end_column":31,"label":null}],"children":[]}
  $ ../../src/main.exe explain E0300
  E0300
  E0300: These types do not match. The message above shows the expected and actual types; convert explicitly, for example `i64(x)`, if that is what you meant.
  $ ../../src/main.exe explain E9999
  error: unknown diagnostic code E9999
  [1]
  $ printf 'fn f(): i32 { return 42 }\n' > nomains.va
  $ ../../src/main.exe check -Wno-unused nomains.va
  $ echo check-ok
  check-ok
