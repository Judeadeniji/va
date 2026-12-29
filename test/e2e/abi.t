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
