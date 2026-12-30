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
  global 1
  small 5
  eval 10
  both 6
  ret 203
  closure 20
  global 1
  small 5
  eval 10
  both 6
  ret 203
  closure 20
  global 1
  small 5
  eval 10
  both 6
  ret 203
  closure 20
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
  fwd 5 both 5 temp 20
  fwd 5 both 5 temp 20
  fwd 5 both 5 temp 20
  fwd 5 both 5 temp 20
  $ ../../src/main.exe dump --mode release-fast --llvm elide.va 2>/dev/null | grep -o 'call i64 (ptr) @va.leaf(ptr noalias readonly %slot.x.0)'
  call i64 (ptr) @va.leaf(ptr noalias readonly %slot.x.0)
  $ ../../src/main.exe dump --mode release-fast --llvm elide.va 2>/dev/null | grep -o 'call i64 (ptr, ptr) @va.both(ptr noalias readonly %slot.big.0, ptr noalias readonly %t[0-9]*)'
  call i64 (ptr, ptr) @va.both(ptr noalias readonly %slot.big.0, ptr noalias readonly %t7)
