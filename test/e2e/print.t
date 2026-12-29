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
  $ ../../src/main.exe run --target x86_64-linux-gnu puts.va
  hello from puts
  $ printf 'fn main(): i32 { x = 2\n return x }\n' > bad.va
  $ ../../src/main.exe check --color=always bad.va 2>&1 | head -1 | sed 's/\x1b/E/g'
  E[1;31merrorE[0m[E[2mE0307E[0m]: `x` has not been declared. Write `const x = ...` for a value that never changes, or `var x = ...` if it changes

Discard syntax: `_ = expr` discards, `const _` is rejected:

  $ cat > discard.va <<'EOF2'
  > fn f(): i32 { return 42 }
  > fn main(): i32 {
  >     _ = f()
  >     const [a, _] = [20, 22]
  >     return a
  > }
  > EOF2
  $ ../../src/main.exe run discard.va; echo $?
  20
  $ printf 'fn f(): i32 { return 42 }\nfn main(): i32 {\n    const _ = f()\n    return 0\n}\n' > nodiscard.va
  $ ../../src/main.exe check nodiscard.va 2>&1 | head -1
  error[E0307]: `const _ = ...` does not declare anything. To discard a value, write `_ = ...`
  $ ../../src/main.exe fmt discard.va && cat discard.va
  fn f(): i32 {
      return 42
  }
  fn main(): i32 {
      _ = f()
      const [a, _] = [20, 22]
      return a
  }
