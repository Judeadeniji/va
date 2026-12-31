Internal calling convention: copy means copy at every size. A large
parameter keeps its call-time value even when a global, a later
argument, or another pointer writes the source during the call.

  $ cat > break.va <<'EOF2'
  > const fmt = @import("fmt")
  > struct Big { a: i64, b: i64, c: i64, d: i64 }
  > struct Small { a: i64, b: i64 }
  > var g: Big = Big { a: 1, b: 2, c: 3, d: 4 }
  > fn read_big(x: Big): i64 {
  >     unsafe { g.a = 99 }
  >     return x.a
  > }
  > fn mutate(p: *Big): i64 {
  >     unsafe { p.a = 77 }
  >     return 0
  > }
  > fn pair(x: Big, y: i64): i64 { return x.a + y }
  > fn both(x: Big, z: Big, p: *Big): i64 {
  >     unsafe { p.a = 55 }
  >     return x.a + z.a
  > }
  > fn make_big(v: i64): Big {
  >     return Big { a: v, b: v + 1, c: v + 2, d: v + 3 }
  > }
  > fn main(): void | error {
  >     var big = Big { a: 10, b: 20, c: 30, d: 40 }
  >     fmt.println("global {}", [read_big(unsafe { g })])?
  >     fmt.println("small {}", [Small { a: 5, b: 6 }.a])?
  >     fmt.println("eval {}", [pair(big, mutate(&big))])?
  >     var big2 = Big { a: 3, b: 0, c: 0, d: 0 }
  >     fmt.println("both {}", [both(big2, big2, &big2)])?
  >     const made = make_big(100)
  >     fmt.println("ret {}", [made.a + made.d])?
  >     const f = fn(x: Big): i64 { return x.b }
  >     fmt.println("closure {}", [f(big)])?
  >     return
  > }
  > EOF2
  $ for mode in "" --release-safe --release-fast --release-small; do ../../src/main.exe run $mode break.va; done
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> break.va:32:5
     |
  32 |     return
     |     ^^^^^^
  global 1
  small 5
  eval 10
  both 6
  ret 203
  closure 20
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> break.va:32:5
     |
  32 |     return
     |     ^^^^^^
  global 1
  small 5
  eval 10
  both 6
  ret 203
  closure 20
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> break.va:32:5
     |
  32 |     return
     |     ^^^^^^
  global 1
  small 5
  eval 10
  both 6
  ret 203
  closure 20
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> break.va:32:5
     |
  32 |     return
     |     ^^^^^^
  global 1
  small 5
  eval 10
  both 6
  ret 203
  closure 20

Copy elision: in release builds a large argument from a non-escaping
local, a forwarded parameter, or a result temporary passes existing
private memory instead of a fresh copy. The same source passed twice
elides at most once. Snapshot semantics above are unchanged.

  $ cat > elide.va <<'EOF2'
  > const fmt = @import("fmt")
  > struct Big { a: i64, b: i64, c: i64, d: i64 }
  > #[inline(never)]
  > fn leaf(x: Big): i64 { return x.a +% x.d }
  > #[inline(never)]
  > fn fwd(x: Big): i64 { return leaf(x) }
  > #[inline(never)]
  > fn both(x: Big, z: Big): i64 { return x.a +% z.d }
  > #[inline(never)]
  > fn make(v: i64): Big { return Big { a: v, b: v, c: v, d: v } }
  > fn main(): void | error {
  >     const big = Big { a: 1, b: 2, c: 3, d: 4 }
  >     fmt.println("fwd {} both {} temp {}", [fwd(big), both(big, big), leaf(make(10))])?
  >     return
  > }
  > EOF2
  $ for mode in "" --release-safe --release-fast --release-small; do ../../src/main.exe run $mode elide.va; done
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> elide.va:14:5
     |
  14 |     return
     |     ^^^^^^
  fwd 5 both 5 temp 20
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> elide.va:14:5
     |
  14 |     return
     |     ^^^^^^
  fwd 5 both 5 temp 20
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> elide.va:14:5
     |
  14 |     return
     |     ^^^^^^
  fwd 5 both 5 temp 20
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> elide.va:14:5
     |
  14 |     return
     |     ^^^^^^
  fwd 5 both 5 temp 20
  $ ../../src/main.exe dump --mode release-fast --llvm elide.va 2>/dev/null | grep -o 'call i64 (ptr) @va.leaf(ptr noalias readonly %slot.x.0)'
  call i64 (ptr) @va.leaf(ptr noalias readonly %slot.x.0)
  $ ../../src/main.exe dump --mode release-fast --llvm elide.va 2>/dev/null | grep -o 'call i64 (ptr, ptr) @va.both(ptr noalias readonly %slot.big.0, ptr noalias readonly %t[0-9]*)'
  call i64 (ptr, ptr) @va.both(ptr noalias readonly %slot.big.0, ptr noalias readonly %t7)

Two-word transport: slice and str parameters travel internally as
pointer and length pieces. Layout, semantics, and the C boundary are
unchanged; empty and const slices, returned strings, closures, and
function values keep working in every mode.

  $ cat > twoword.va <<'EOF2'
  > const fmt = @import("fmt")
  > fn sum(xs: []i64): i64 {
  >     var t: i64 = 0
  >     for x in xs { t = t +% x }
  >     return t
  > }
  > fn greet(s: str): str { return s }
  > fn empty_len(xs: []const i64): i64 { return i64(xs.len) }
  > fn main(): void | error {
  >     var xs: [4]i64 = [1, 2, 3, 4]
  >     const f = fn(s: str): i64 { return i64(s.len) }
  >     const g = sum
  >     fmt.println("{} {} {} {} {}", [sum(xs[0..4]), greet("héllo").len, empty_len(xs[0..0]), f("abc"), g(xs[1..3])])?
  >     return
  > }
  > EOF2
  $ for mode in "" --release-safe --release-fast --release-small; do ../../src/main.exe run $mode twoword.va; done
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
     --> twoword.va:10:9
     |
  10 |     var xs: [4]i64 = [1, 2, 3, 4]
     |         ^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> twoword.va:14:5
     |
  14 |     return
     |     ^^^^^^
  10 6 0 3 5
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
     --> twoword.va:10:9
     |
  10 |     var xs: [4]i64 = [1, 2, 3, 4]
     |         ^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> twoword.va:14:5
     |
  14 |     return
     |     ^^^^^^
  10 6 0 3 5
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
     --> twoword.va:10:9
     |
  10 |     var xs: [4]i64 = [1, 2, 3, 4]
     |         ^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> twoword.va:14:5
     |
  14 |     return
     |     ^^^^^^
  10 6 0 3 5
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
     --> twoword.va:10:9
     |
  10 |     var xs: [4]i64 = [1, 2, 3, 4]
     |         ^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> twoword.va:14:5
     |
  14 |     return
     |     ^^^^^^
  10 6 0 3 5
  $ ../../src/main.exe dump --mode release-fast --llvm twoword.va 2>/dev/null | grep -o 'define i64 @va.sum(ptr %v0.ptr, i64 %v0.len)'
  define i64 @va.sum(ptr %v0.ptr, i64 %v0.len)
  $ ../../src/main.exe dump --mode release-fast --llvm twoword.va 2>/dev/null | grep -o 'define { ptr, i64 } @va.greet(ptr %v0.ptr, i64 %v0.len)'
  define { ptr, i64 } @va.greet(ptr %v0.ptr, i64 %v0.len)
