Phase 4: real VA programs compile end to end (opt -passes=verify runs in
the driver), panic exits 101 with defers running LIFO, no libc.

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
  exit=21

Overflow panics with exit 101 and a diagnostic.

  $ cat > overflow.va <<'EOF'
  > fn main(): i32 { var x: i32 = 2147483647
  >     return x + 1 }
  > EOF
  $ ../../src/main.exe run overflow.va 2>&1; echo "exit=$?"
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
  thread 0 panicked: deep at panic.va:6:5
  
  stack backtrace:
     0: boom
     1: main
  exit=101
  $ VA_BACKTRACE=0 ../../src/main.exe run panic.va 2>&1; echo "exit=$?"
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
  exit=4

No libc linkage.

  $ ../../src/main.exe build main.va
  $ if command -v readelf >/dev/null 2>&1; then readelf -l ./main | grep -q INTERP || echo "no libc: yes"; fi
  no libc: yes
