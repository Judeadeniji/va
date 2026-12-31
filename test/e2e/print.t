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
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
    --> hello.va:8:5
    |
  8 |     return
    |     ^^^^^^
  hello 42
  7
  oops
  $ ../../src/main.exe build hello.va && ls hello && ./hello
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
    --> hello.va:8:5
    |
  8 |     return
    |     ^^^^^^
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

Buffered stdout flushes on exit, error return, and panic:

  $ cat > buf_exit.va <<'EOF2'
  > const fmt = @import("fmt")
  > fn main(): void | error {
  >     fmt.print("hello {}", [42])?
  >     return
  > }
  > EOF2
  $ ../../src/main.exe run buf_exit.va; echo " exit:$?"
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
    --> buf_exit.va:4:5
    |
  4 |     return
    |     ^^^^^^
  hello 42 exit:0
  $ cat > buf_err.va <<'EOF2'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > const backdrop = @import("backdrop")
  > fn main(): void | error {
  >     fmt.print("before error", [])?
  >     io.flush_stdout(backdrop.root())?
  >     return io.IoError.WriteFailed
  > }
  > EOF2
  $ ../../src/main.exe run buf_err.va 2>/dev/null; echo " err:$?"
  before error err:1
  $ cat > buf_panic.va <<'EOF2'
  > const fmt = @import("fmt")
  > fn main(): void | error {
  >     fmt.print("before panic", [])?
  >     var xs: [2]i32 = [1, 2]
  >     var i: usize = 5
  >     fmt.println("{}", [xs[i]])?
  >     return
  > }
  > EOF2
  $ ../../src/main.exe run buf_panic.va 2>/dev/null; echo " panic:$?"
  before panic panic:101
