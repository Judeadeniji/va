va fmt: AST formatter, --check, invalid input untouched (D-SYN-8).

  $ cat > ugly.va <<'EOF'
  > // greeting
  > fn main():i32{
  > return 42 // answer
  > }
  > EOF
  $ ../../src/main.exe --check fmt ugly.va; echo exit=$?
  warning: ugly.va is not formatted
  exit=1
  $ ../../src/main.exe fmt ugly.va && cat ugly.va
  // greeting
  fn main(): i32 {
      return 42 // answer
  }
  $ ../../src/main.exe --check fmt ugly.va; echo exit=$?
  exit=0
  $ ../../src/main.exe run ugly.va; echo exit=$?
  exit=42
  $ printf 'fn broken( {\n' > bad.va
  $ ../../src/main.exe fmt bad.va 2>/dev/null; echo exit=$?
  exit=1
  $ cat bad.va
  fn broken( {
  $ printf 'fn f(a:i32,b:i32):i32{return a+b}\n' | ../../src/main.exe fmt -
  fn f(a: i32, b: i32): i32 {
      return a + b
  }

Formatting the whole standard library is idempotent, and the formatted
sources still compile and run. Regression: `return struct { ... }` in
mem and collections lost its `struct` keyword, leaving a block that no
longer parsed.

  $ STD=$(dirname $(readlink -f ../../src/main.exe))/../../../stdlib
  $ cp -r $STD stdlibfmt
  $ for d in stdlibfmt/*/; do ../../src/main.exe fmt -q "$d" || echo "fmt failed $d"; done; echo fmt=0
  fmt=0
  $ for d in stdlibfmt/*/; do ../../src/main.exe fmt -q --check "$d" || echo "check failed $d"; done; echo check=0
  check=0
  $ grep -q "return struct" stdlibfmt/mem/src/allocator.va && grep -q "return struct" stdlibfmt/collections/src/list.va && echo struct-kept
  struct-kept
  $ cat > usestd.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > const collections = @import("collections")
  > fn main(): i32 {
  >     if !mem.is_power_of_two(16) || mem.is_power_of_two(12) { return 1 }
  >     if mem.align_up(13, 8) != 16 { return 2 }
  >     var storage: [65536]u8
  >     var fx = heap.fixed(storage[0..65536])
  >     defer unsafe { fx.deinit() }
  >     var xs = collections.List(i32).init(fx.allocator())
  >     var i: i32 = 0
  >     while i < 10 {
  >         if @is_error(xs.push(i * i)) { return 3 }
  >         i = i + 1
  >     }
  >     var total: i32 = 0
  >     var j: usize = 0
  >     while j < xs.len() {
  >         total = total + xs.view()[j]
  >         j = j + 1
  >     }
  >     if total != 285 { return 4 }
  >     return 42
  > }
  > EOF
  $ VA_STDLIB_DIR=$PWD/stdlibfmt ../../src/main.exe run usestd.va; echo exit=$?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> usestd.va:11:12
     |
  11 |     var i: i32 = 0
     |            ^^^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> usestd.va:16:16
     |
  16 |     var total: i32 = 0
     |                ^^^
  exit=42

Vector literals keep their type once when formatted.

  $ printf 'fn main(): i32 { const v = vec(i32, 4) { 1, 2, 3, 4 } return v[0] }\n' | ../../src/main.exe fmt -
  fn main(): i32 {
      const v = vec(i32, 4) { 1, 2, 3, 4 }
      return v[0]
  }
