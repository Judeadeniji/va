Phase 4: real VA programs compile end to end, panic exits 101 with
defers running LIFO, no libc.

  $ cat > main.va <<'EOF'
  > fn add(a: i32, b: i32): i32 { return a + b }
  > fn main(): i32 {
  >     var total: i32 = 0
  >     var i: i32 = 0
  >     while i < 5 {
  >         total = add(total, i)
  >         i = i + 1
  >     }
  >     return total + 32
  > }
  > EOF
  $ ../../src/main.exe run main.va; echo "exit=$?"
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> main.va:3:16
    |
  3 |     var total: i32 = 0
    |                ^^^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> main.va:4:12
    |
  4 |     var i: i32 = 0
    |            ^^^
  exit=42

Defer LIFO on normal exit (log becomes 21, not 12).

  $ cat > defer.va <<'EOF'
  > var log: i32 = 0
  > fn mark(n: i32): void { unsafe { log = log * 10 + n } }
  > fn work(): void {
  >     defer mark(1)
  >     defer mark(2)
  > }
  > fn main(): i32 { work()
  >     return unsafe { log } }
  > EOF
  $ ../../src/main.exe run defer.va; echo "exit=$?"
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> defer.va:1:10
    |
  1 | var log: i32 = 0
    |          ^^^
  exit=21

Overflow panics with exit 101 and a diagnostic.

  $ cat > overflow.va <<'EOF'
  > fn main(): i32 { var x: i32 = 2147483647
  >     return x + 1 }
  > EOF
  $ ../../src/main.exe run overflow.va 2>&1; echo "exit=$?"
  warning[W0022]: `x` is declared with `var` but never changed; use `const` so readers know it stays put
    --> overflow.va:1:22
    |
  1 | fn main(): i32 { var x: i32 = 2147483647
    |                      ^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> overflow.va:1:25
    |
  1 | fn main(): i32 { var x: i32 = 2147483647
    |                         ^^^
  thread 0 panicked: integer overflow at overflow.va:2:12
  
  stack backtrace:
     0: main
  exit=101

Bounds check panics with exit 101.

  $ cat > bounds.va <<'EOF'
  > fn main(): i32 { var xs: [3]i32 = [10, 20, 30]
  >     return xs[5] }
  > EOF
  $ ../../src/main.exe run bounds.va 2>&1; echo "exit=$?"
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
    --> bounds.va:1:22
    |
  1 | fn main(): i32 { var xs: [3]i32 = [10, 20, 30]
    |                      ^^
  thread 0 panicked: index out of bounds at bounds.va:2:12
  
  stack backtrace:
     0: main
  exit=101

Explicit panic unwinds through defers to the task boundary, exit 101.

  $ cat > panic.va <<'EOF'
  > var log: i32 = 0
  > fn mark(n: i32): void { unsafe { log = log * 10 + n } }
  > fn boom(): i32 {
  >     defer mark(1)
  >     defer mark(2)
  >     panic("deep")
  > }
  > fn main(): i32 { return boom() }
  > EOF
  $ ../../src/main.exe run panic.va 2>&1; echo "exit=$?"
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> panic.va:1:10
    |
  1 | var log: i32 = 0
    |          ^^^
  thread 0 panicked: deep at panic.va:6:5
  
  stack backtrace:
     0: boom
     1: main
  exit=101
  $ VA_BACKTRACE=0 ../../src/main.exe run panic.va 2>&1; echo "exit=$?"
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> panic.va:1:10
    |
  1 | var log: i32 = 0
    |          ^^^
  thread 0 panicked: deep at panic.va:6:5
  exit=101

Error union propagation from main exits 1.

  $ cat > err.va <<'EOF'
  > enum(error) FileError { NotFound, Denied }
  > fn read_it(): i32 | FileError { return FileError.NotFound }
  > fn main(): void | FileError { var v = read_it()?
  >     if v == 0 { } }
  > EOF
  $ ../../src/main.exe run err.va; echo "exit=$?"
  warning[W0022]: `v` is declared with `var` but never changed; use `const` so readers know it stays put
    --> err.va:3:35
    |
  3 | fn main(): void | FileError { var v = read_it()?
    |                                   ^
  warning[W0018]: this if block is empty; remove it or write the code it was meant to hold
    --> err.va:4:15
    |
  4 |     if v == 0 { } }
    |               ^^^
  error: main returned an error
  exit=1

Structs, enums, slices and recursion.

  $ cat > shapes.va <<'EOF'
  > struct P { x: i32, y: i32 }
  > enum Shape { Circle(radius: i32), Empty }
  > fn area(s: Shape): i32 {
  >     return switch s {
  >         case Shape.Circle => |radius| { radius * 2 }
  >         case Shape.Empty { 0 }
  >     }
  > }
  > fn fib(n: i32): i32 { return if n < 2 { n } else { fib(n - 1) + fib(n - 2) } }
  > fn main(): i32 { var p = P { x: 3, y: 4 }
  >     var xs: [3]i32 = [10, 20, 30]
  >     var s: []i32 = xs[0..3]
  >     return area(Shape.Circle(radius: p.x)) + s[1] + fib(5) - 27 }
  > EOF
  $ ../../src/main.exe run shapes.va; echo "exit=$?"
  warning[W0022]: `p` is declared with `var` but never changed; use `const` so readers know it stays put
     --> shapes.va:10:22
     |
  10 | fn main(): i32 { var p = P { x: 3, y: 4 }
     |                      ^
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
     --> shapes.va:11:9
     |
  11 |     var xs: [3]i32 = [10, 20, 30]
     |         ^^
  warning[W0022]: `s` is declared with `var` but never changed; use `const` so readers know it stays put
     --> shapes.va:12:9
     |
  12 |     var s: []i32 = xs[0..3]
     |         ^
  exit=4

No libc linkage.

  $ ../../src/main.exe build main.va
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> main.va:3:16
    |
  3 |     var total: i32 = 0
    |                ^^^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> main.va:4:12
    |
  4 |     var i: i32 = 0
    |            ^^^
  $ if command -v readelf >/dev/null 2>&1; then readelf -l ./main | grep -q INTERP || echo "no libc: yes"; fi
  no libc: yes

Float literals are bit-exact at their declared width: f32 decimals
round to binary32 (including subnormal, overflow to infinity,
negative zero, hex form, globals, and vec lanes), f64 unchanged.

  $ cat > f32lit.va <<'EOF'
  > const G: f32 = 0.1
  > fn bits32(x: f32): u32 {
  >     const b: u32 = @bit_cast(x)
  >     return b
  > }
  > fn bits64(x: f64): u64 {
  >     const b: u64 = @bit_cast(x)
  >     return b
  > }
  > fn main(): i32 {
  >     const a: f32 = 0.1
  >     const b: f32 = -0.1
  >     const c: f32 = 1e-40
  >     const d: f32 = 1e40
  >     const e: f32 = -0.0
  >     const h: f32 = 0x1.99999ap-4
  >     const k: f32 = 1.6666586697e-01
  >     const v = vec(f32, 4) { 0.1, -0.1, 1e-40, 2.5 }
  >     var xs: [4]f32 = [0.0, 0.0, 0.0, 0.0]
  >     @vec_store(xs[0..4], 0, v)
  >     const g: f64 = 0.1
  >     if bits32(a) != u32(0x3dcccccd) { return 1 }
  >     if bits32(b) != u32(0xbdcccccd) { return 2 }
  >     if bits32(c) != u32(0x000116c2) { return 3 }
  >     if bits32(d) != u32(0x7f800000) { return 4 }
  >     if bits32(e) != u32(0x80000000) { return 5 }
  >     if bits32(h) != u32(0x3dcccccd) { return 6 }
  >     if bits32(k) != u32(0x3e2aaa75) { return 7 }
  >     if bits32(xs[0]) != u32(0x3dcccccd) { return 8 }
  >     if bits32(xs[1]) != u32(0xbdcccccd) { return 9 }
  >     if bits32(xs[2]) != u32(0x000116c2) { return 10 }
  >     if bits32(G) != u32(0x3dcccccd) { return 11 }
  >     if bits64(g) >> 32 != u64(0x3fb99999) { return 12 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run f32lit.va; echo "exit=$?"
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
     --> f32lit.va:19:9
     |
  19 |     var xs: [4]f32 = [0.0, 0.0, 0.0, 0.0]
     |         ^^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> f32lit.va:21:14
     |
  21 |     const g: f64 = 0.1
     |              ^^^
  exit=42
