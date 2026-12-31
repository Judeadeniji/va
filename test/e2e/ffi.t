FFI import declaration and call symbol agree; undefined foreign symbol
is a link error, not invalid LLVM. Float-to-int cast traps on inf.
D-SYS intrinsics rotate/unaligned work.

  $ cat > ffi.va <<'EOF'
  > extern "C" fn va_missing(x: i32): i32
  > fn main(): i32 { return unsafe { va_missing(1) } }
  > EOF
  $ ../../src/main.exe dump --llvm ffi.va | grep va_missing
  declare i32 @va_missing(i32)
    %t1 = insertvalue { ptr, ptr } zeroinitializer, ptr @va_missing, 0, !dbg !12
    %v2 = call i32 (i32) @va_missing(i32 1), !dbg !13
  $ ../../src/main.exe run ffi.va 2>&1 | head -1
  ld.lld: error: undefined symbol: va_missing
  $ cat > libc_tls.va <<'EOF'
  > extern "c" fn malloc(n: usize): [*]u8
  > extern "c" fn free(p: [*]u8): void
  > fn main(): i32 {
  >     const p = unsafe { malloc(32) }
  >     if p == null { return 1 }
  >     unsafe { free(p) }
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe run --target x86_64-linux-gnu libc_tls.va; echo $?
  0
  $ cat > floatcast.va <<'EOF'
  > fn main(): i32 {
  >     const x: f64 = 1.0 / 0.0
  >     const y: i32 = @int_cast(x)
  >     return y
  > }
  > EOF
  $ ../../src/main.exe run floatcast.va; echo exit=$?
  thread 0 panicked: float cast out of range at floatcast.va:3:20
  
  stack backtrace:
     0: main
  exit=101
  $ cat > rotate.va <<'EOF'
  > fn main(): i32 {
  >     const x: u32 = @rotate_left(1, 4)
  >     return i32(x)
  > }
  > EOF
  $ ../../src/main.exe run rotate.va; echo exit=$?
  exit=16
  $ cat > range.va <<'EOF'
  > fn main(): i32 {
  >     var total: i32 = 0
  >     for i in 1..5 { total = total + i }
  >     return total + 32
  > }
  > EOF
  $ ../../src/main.exe run range.va; echo exit=$?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> range.va:2:16
    |
  2 |     var total: i32 = 0
    |                ^^^
  exit=42
  $ cat > defer.va <<'EOF'
  > fn main(): i32 {
  >     var total: i32 = 0
  >     var i: i32 = 0
  >     while i < 3 {
  >         defer { total = total + i }
  >         i = i + 1
  >     }
  >     return total
  > }
  > EOF
  $ ../../src/main.exe run defer.va; echo exit=$?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> defer.va:2:16
    |
  2 |     var total: i32 = 0
    |                ^^^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> defer.va:3:12
    |
  3 |     var i: i32 = 0
    |            ^^^
  warning[W0011]: `defer` inside a loop registers one more deferred call on every iteration, and they all run when the function returns; move it out of the loop or use a block-scoped cleanup
    --> defer.va:5:9
    |
  5 |         defer { total = total + i }
    |         ^^^^^^^^^^^^^^^^^^^^^^^^^^^
  exit=3

Inline asm is Intel syntax on x86; outputs are tied read-write
operands written back into their variables, inputs and clobbers are
declared, and the expression form yields the output value:

  $ cat > asm_add.va <<'EOF'
  > fn main(): i32 {
  >     var x: i64 = 10
  >     var y: i64 = 32
  >     unsafe {
  >         asm("add {0}, {1}", [x] : outputs, [y] : inputs, "memory" : clobbers)
  >     }
  >     return i32(x)
  > }
  > EOF
  $ ../../src/main.exe run asm_add.va; echo exit=$?
  warning[W0022]: `x` is declared with `var` but never changed; use `const` so readers know it stays put
    --> asm_add.va:2:9
    |
  2 |     var x: i64 = 10
    |         ^
  warning[W0022]: `y` is declared with `var` but never changed; use `const` so readers know it stays put
    --> asm_add.va:3:9
    |
  3 |     var y: i64 = 32
    |         ^
  exit=42
  $ cat > asm_mov.va <<'EOF'
  > fn main(): i32 {
  >     var x: i64 = 0
  >     unsafe { asm("mov {0}, 42", [x] : outputs) }
  >     return i32(x)
  > }
  > EOF
  $ ../../src/main.exe run asm_mov.va; echo exit=$?
  warning[W0022]: `x` is declared with `var` but never changed; use `const` so readers know it stays put
    --> asm_mov.va:2:9
    |
  2 |     var x: i64 = 0
    |         ^
  exit=42
  $ cat > asm_expr.va <<'EOF'
  > fn main(): i32 {
  >     var x: i64 = 5
  >     const doubled = unsafe { asm("add {0}, {0}", [x] : outputs) }
  >     return i32(doubled + x)
  > }
  > EOF
  $ ../../src/main.exe run asm_expr.va; echo exit=$?
  warning[W0022]: `x` is declared with `var` but never changed; use `const` so readers know it stays put
    --> asm_expr.va:2:9
    |
  2 |     var x: i64 = 5
    |         ^
  exit=20
  $ cat > asm_att.va <<'EOF'
  > fn main(): i32 {
  >     unsafe { asm("mov $42, %eax") }
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check asm_att.va >att.out 2>&1; echo "exit=$?"; grep -c "AT&T syntax" att.out
  exit=1
  1

Release builds internalize the whole program but preserve the entry
point and pub extern "c" exports as external symbols.

  $ cat > export_answer.va <<'EOF'
  > pub extern "c" fn va_answer(): i32 {
  >     return 42
  > }
  > fn main(): i32 {
  >     return unsafe { va_answer() }
  > }
  > EOF
  $ ../../src/main.exe build --release-fast export_answer.va -o export_answer && ./export_answer; echo exit=$?
  exit=42
  $ ../../src/main.exe dump --asm --release-fast export_answer.va > export_answer.s && grep -E '^(_start|main|va_answer|memcpy):' export_answer.s | sed 's/:.*//'
  memcpy
  main
  va_answer
  _start
