Printing to stdout/stderr, default binary naming, diagnostic colors.

  $ cat > hello.va <<'EOF2'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > fn main(): void | io.IoError {
  >     fmt.println("hello {}", [42])?
  >     const x = 7
  >     fmt.println("{x}")?
  >     fmt.eprintln("oops")?
  >     return
  > }
  > EOF2
  $ ../../src/main.exe run hello.va
  hello 42
  7
  oops
  $ ../../src/main.exe build hello.va && ls hello && ./hello
  hello
  hello 42
  7
  oops
  $ cat > puts.va <<'EOF2'
  > extern "c" fn puts(s: [*:0]u8): i32
  > fn main(): i32 {
  >     unsafe { puts("hello from puts") }
  >     return 0
  > }
  > EOF2
  $ ../../src/main.exe run -lc puts.va
  hello from puts
  $ printf 'fn main(): i32 { x = 2\n return x }\n' > bad.va
  $ ../../src/main.exe check --color=always bad.va 2>&1 | head -1 | sed 's/\x1b/E/g'
  E[1;31merrorE[0m[E[2mE0307E[0m]: `x` has not been declared. Write `const x = ...` for a value that never changes, or `var x = ...` if it changes
