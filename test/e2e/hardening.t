Core hardening regressions: literal bounds, recursive types, void
returns, main signatures (D-RUN-1), null optionals, slice coercion.

  $ cat > lits.va <<'EOF'
  > fn main(): i32 {
  >     const x: u64 = 18446744073709551615
  >     const y: i64 = -9223372036854775808
  >     return if x > 9223372036854775807 && y < 0 { 42 } else { 0 }
  > }
  > EOF
  $ ../../src/main.exe run lits.va; echo "exit=$?"
  exit=42
  $ echo 'struct Node { next: Node, v: i32 }
  > fn main(): i32 { return 42 }' > rec.va
  $ ../../src/main.exe run rec.va; echo "exit=$?"
  error[E0320]: struct `Node` contains itself by value through `Node` has infinite size; use a pointer or slice
    --> rec.va:1:8
    |
  1 | struct Node { next: Node, v: i32 }
    |        ^^^^
  exit=1
  $ cat > node.va <<'EOF'
  > struct Node { next: ?*Node, v: i32 }
  > fn main(): i32 {
  >     var n = Node { next: null, v: 42 }
  >     return n.v
  > }
  > EOF
  $ ../../src/main.exe run node.va; echo "exit=$?"
  warning[W0022]: `n` is declared with `var` but never changed; use `const` so readers know it stays put
    --> node.va:3:9
    |
  3 |     var n = Node { next: null, v: 42 }
    |         ^
  exit=42
  $ echo 'fn main(): i32 { }' > void.va
  $ ../../src/main.exe run void.va; echo "exit=$?"
  error[E0314]: `main` can finish without returning a value of type i32. Add `return ...` on every path that reaches the end.
    --> void.va:1:4
    |
  1 | fn main(): i32 { }
    |    ^^^^
  exit=1
  $ echo 'fn main(x: i32): str { return "hi" }' > sig.va
  $ ../../src/main.exe run sig.va; echo "exit=$?"
  error[E0300]: `main` must take no arguments and return nothing, `i32`, or `void | error` for an error type. For example: `fn main(): i32 { return 0 }`
    --> sig.va:1:1
    |
  1 | fn main(x: i32): str { return "hi" }
    | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
  exit=1
  $ cat > slice.va <<'EOF'
  > fn f(xs: []i32): i32 { return xs[0] + xs[1] }
  > fn main(): i32 { return f([40, 2]) }
  > EOF
  $ ../../src/main.exe run slice.va; echo "exit=$?"
  exit=42

Array and slice aliasing through places:

  $ cat > alias.va <<'VAEOF'
  > fn main(): i32 { var buf: [3]i32 = [1, 2, 3]
  >     buf[0] = 40
  >     var s = buf[0..3]
  >     s[1] = 2
  >     return buf[0] + buf[1] }
  > VAEOF
  $ ../../src/main.exe run alias.va; echo $?
  42

Narrowing payloads and captures:

  $ cat > narrow.va <<'VAEOF'
  > enum(error) E { Bad }
  > fn f(): i32 | E { return 42 }
  > fn main(): i32 { const v = f()
  >     return if @is_error(v) { 0 } else { v }
  > }
  > VAEOF
  $ ../../src/main.exe run narrow.va; echo $?
  42
  $ cat > capture.va <<'VAEOF'
  > enum(error) E { Bad }
  > fn f(): i32 | E { return 42 }
  > fn main(): i32 { return if (f()) |ok| { ok } else { 0 } }
  > VAEOF
  $ ../../src/main.exe run capture.va; echo $?
  42

Pointer receiver methods mutate:

  $ cat > method.va <<'VAEOF'
  > struct P { x: i32 }
  > fn inc(self: *P): void { self.x = self.x + 1 }
  > fn get(self: *P): i32 { return self.x }
  > fn main(): i32 { var p = P { x: 41 }
  >     p.inc()
  >     return p.get() }
  > VAEOF
  $ ../../src/main.exe run method.va; echo $?
  42

Escape analysis crosses blocks and derived slices:

  $ cat > escape.va <<'VAEOF'
  > fn bad(c: bool): []i32 { var buf: [3]i32 = [1, 2, 3]
  >     const s = buf[0..2]
  >     if c { }
  >     return s }
  > fn main(): i32 { return bad(true)[0] }
  > VAEOF
  $ ../../src/main.exe run escape.va 2>&1 | grep -c E0510; true
  1

Global field assignment stores:

  $ cat > global.va <<'VAEOF'
  > struct G { a: i32 }
  > var g = G { a: 1 }
  > fn main(): i32 { unsafe { g.a = 42 }
  >     return unsafe { g.a } }
  > VAEOF
  $ ../../src/main.exe run global.va; echo $?
  42

Unreachable is an error in debug too:

  $ printf 'fn main(): i32 { return 42\n    1 }\n' > dead.va
  $ ../../src/main.exe run dead.va 2>&1 | grep -c "error\[E0503\]"; true
  1

Unreachable after panic and never calls is an error in every mode:

  $ cat > dead_panic.va <<'VAEOF'
  > fn die(): never { panic("x") }
  > fn f(c: bool): void {
  >     if c {
  >         panic("hrlo")
  >         var x = 1
  >         assert(x == 1, "y")
  >     }
  >     var y = die()
  >     assert(y == y, "z")
  > }
  > fn main(): i32 { return 0 }
  > VAEOF
  $ ../../src/main.exe check dead_panic.va 2>&1 | grep -oE 'error\[E0503\]: unreachable code: this can never run|note: the expression above never returns'; true
  error[E0503]: unreachable code: this can never run
  note: the expression above never returns
  error[E0503]: unreachable code: this can never run
  note: the expression above never returns
  $ ../../src/main.exe check --mode release-safe dead_panic.va 2>&1 | grep -c 'error\[E0503\]'; true
  2

Closure captures by copy:

  $ cat > closure.va <<'VAEOF'
  > fn apply(f: fn(x: i32): i32): i32 { return f(2) }
  > fn main(): i32 { var base = 40
  >     return apply(fn(x: i32): i32 { return x + base }) }
  > VAEOF
  $ ../../src/main.exe run closure.va; echo $?
  warning[W0022]: `base` is declared with `var` but never changed; use `const` so readers know it stays put
    --> closure.va:2:22
    |
  2 | fn main(): i32 { var base = 40
    |                      ^^^^
  42

Destructuring parameters:

  $ cat > destructure.va <<'VAEOF'
  > fn sum([a, b]: (i32, i32)): i32 { return a + b }
  > fn main(): i32 { return sum([40, 2]) }
  > VAEOF
  $ ../../src/main.exe run destructure.va; echo $?
  42

Inline asm operands and clobbers:

  $ cat > asm.va <<'VAEOF'
  > fn main(): i32 { var x: i32 = 40
  >     var y: i32 = 2
  >     var r: i32 = unsafe { asm("add {0}, {1}", [x] : outputs, [y] : inputs, "memory" : clobbers) }
  >     return r }
  > VAEOF
  $ ../../src/main.exe run asm.va; echo $?
  warning[W0022]: `x` is declared with `var` but never changed; use `const` so readers know it stays put
    --> asm.va:1:22
    |
  1 | fn main(): i32 { var x: i32 = 40
    |                      ^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> asm.va:1:25
    |
  1 | fn main(): i32 { var x: i32 = 40
    |                         ^^^
  warning[W0022]: `y` is declared with `var` but never changed; use `const` so readers know it stays put
    --> asm.va:2:9
    |
  2 |     var y: i32 = 2
    |         ^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> asm.va:2:12
    |
  2 |     var y: i32 = 2
    |            ^^^
  warning[W0022]: `r` is declared with `var` but never changed; use `const` so readers know it stays put
    --> asm.va:3:9
    |
  3 |     var r: i32 = unsafe { asm("add {0}, {1}", [x] : outputs, [y] : inputs, "memory" : clobbers) }
    |         ^
  42

Switch payload fields, guard bindings, errdefer on error exit:

  $ cat > switch.va <<'VAEOF'
  > enum Shape { Rect(w: i32, h: i32), Empty }
  > fn main(): i32 { const s = Shape.Rect(w: 4, h: 2)
  >     return switch s {
  >     case Shape.Rect => |a, b| { a * 10 + b }
  >     case Shape.Empty { 0 }
  >     } }
  > VAEOF
  $ ../../src/main.exe run switch.va; echo $?
  42
  $ cat > errdefer.va <<'VAEOF'
  > enum(error) E { Bad }
  > var g: i32 = 0
  > fn f(): i32 | E { errdefer unsafe { g = g * 10 + 1 }
  >     defer unsafe { g = g * 10 + 2 }
  >     return E.Bad }
  > fn main(): i32 { const v = f()
  >     return if @is_error(v) { unsafe { g } } else { 0 } }
  > VAEOF
  $ ../../src/main.exe run errdefer.va; echo $?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> errdefer.va:2:8
    |
  2 | var g: i32 = 0
    |        ^^^
  21

Rest parameters, for over arrays, annotated block binding:

  $ cat > rest.va <<'VAEOF'
  > fn sum(...xs: i32): i32 { return xs[0] + xs[1] }
  > fn main(): i32 { return sum(40, 2) }
  > VAEOF
  $ ../../src/main.exe run rest.va; echo $?
  42
  $ cat > shadow.va <<'VAEOF'
  > #[allow(unused)]
  > fn main(): i32 { const x = 41
  >     var y: i32 = { const x: i32 = 42
  >         x }
  >     return y }
  > VAEOF
  $ ../../src/main.exe run shadow.va; echo $?
  warning[W0022]: `y` is declared with `var` but never changed; use `const` so readers know it stays put
    --> shadow.va:3:9
    |
  3 |     var y: i32 = { const x: i32 = 42
    |         ^
  warning[W0006]: `x` shadows an outer binding with the same name; rename one of them so reads cannot be mistaken for the outer `x`
    --> shadow.va:3:26
    |
  3 |     var y: i32 = { const x: i32 = 42
    |                          ^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> shadow.va:3:29
    |
  3 |     var y: i32 = { const x: i32 = 42
    |                             ^^^
  42

Missing main, float literals, NaN, equality contents:

  $ printf 'fn f(): i32 { return 42 }\n' > nomain.va
  $ ../../src/main.exe run -Wno-unused nomain.va; echo $?
  error[E0300]: no `main` function
  1
  $ cat > eq.va <<'VAEOF'
  > enum E { A(n: i32), B }
  > fn main(): i32 { const s = "hello world"
  >     const x = 0.0 / 0.0
  >     return if s[0..5] == "hello" && E.A(n: 1) != E.A(n: 2) && x != x && 1.0e30 > 1.0 { 42 } else { 0 } }
  > VAEOF
  $ ../../src/main.exe run eq.va; echo $?
  42

Switch payload shadow narrowing restore, early-exit and field narrowing:

  $ cat > narrow2.va <<'VAEOF'
  > enum(error) E { Bad }
  > enum Shape { Circle(radius: i32 | E), Empty }
  > struct S { f: i32 | E }
  > #[allow(unused)]
  > fn main(): i32 {
  >     const v: i32 | E = 20
  >     if @is_error(v) { return 1 }
  >     switch Shape.Circle(1) {
  >         case Shape.Circle => |v| { }
  >         case Shape.Empty { }
  >     }
  >     var s = S { f: 21 }
  >     if @is_error(s.f) { return 1 }
  >     switch Shape.Circle(41) {
  >         case Shape.Circle => |r| {
  >             if @is_error(r) { return 1 }
  >             if r + v + s.f == 82 { return 42 }
  >             return 2
  >         }
  >         case Shape.Empty { return 3 }
  >     }
  > }
  > VAEOF
  $ ../../src/main.exe run narrow2.va; echo $?
  warning[W0006]: `v` shadows an outer binding with the same name; rename one of them so reads cannot be mistaken for the outer `v`
    --> narrow2.va:9:31
    |
  9 |         case Shape.Circle => |v| { }
    |                               ^
  warning[W0018]: this switch arm block is empty; remove it or write the code it was meant to hold
    --> narrow2.va:9:34
    |
  9 |         case Shape.Circle => |v| { }
    |                                  ^^^
  warning[W0018]: this switch arm block is empty; remove it or write the code it was meant to hold
     --> narrow2.va:10:26
     |
  10 |         case Shape.Empty { }
     |                          ^^^
  warning[W0022]: `s` is declared with `var` but never changed; use `const` so readers know it stays put
     --> narrow2.va:12:9
     |
  12 |     var s = S { f: 21 }
     |         ^
  42

Alias mutation while narrowed rejected:

  $ cat > alias.va <<'VAEOF'
  > enum(error) E { Bad }
  > fn main(): i32 {
  >     var v: i32 | E = 41
  >     const p = &v
  >     if @is_error(v) { return 1 }
  >     unsafe { *p = E.Bad }
  >     return v + 1
  > }
  > VAEOF
  $ ../../src/main.exe run alias.va 2>&1 | grep -c "mutation through alias"; true
  1

Closure use-then-shadow capture and unique closure symbols:

  $ cat > clo.va <<'VAEOF'
  > fn a(): i32 { const x = 10
  >     const f = fn(): i32 { const y = x + 1
  >         const x: i32 = 100
  >         return y + x }
  >     return f() }
  > fn b(): i32 { const x = 20
  >     const g = fn(): i32 { return x + 1 }
  >     return g() }
  > fn main(): i32 { return if a() + b() == 132 { 42 } else { 0 } }
  > VAEOF
  $ ../../src/main.exe run clo.va; echo $?
  warning[W0006]: `x` shadows an outer binding with the same name; rename one of them so reads cannot be mistaken for the outer `x`
    --> clo.va:3:15
    |
  3 |         const x: i32 = 100
    |               ^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> clo.va:3:18
    |
  3 |         const x: i32 = 100
    |                  ^^^
  42

Attributes validated, packed/align layout, link libs collected:

  $ cat > attr.va <<'VAEOF'
  > #[bogus]
  > fn main(): i32 { return 42 }
  > VAEOF
  $ ../../src/main.exe run attr.va 2>&1 | grep -c "unknown attribute"; true
  1
  $ cat > layout.va <<'VAEOF'
  > #[packed]
  > struct P { a: u8, b: i32 }
  > #[align(16)]
  > struct A { a: u8 }
  > #[link("m")]
  > extern "c" fn sqrt(x: f64): f64
  > fn main(): i32 {
  >     var p = P { a: 1, b: 41 }
  >     if @size_of(P) != 5 { return 1 }
  >     if @align_of(A) != 16 { return 2 }
  >     if @size_of(A) != 16 { return 3 }
  >     unsafe { if i32(sqrt(1764.0)) != 42 { return 4 } }
  >     return p.b + i32(p.a)
  > }
  > VAEOF
  $ ../../src/main.exe run layout.va; echo $?
  warning[W0022]: `p` is declared with `var` but never changed; use `const` so readers know it stays put
    --> layout.va:8:9
    |
  8 |     var p = P { a: 1, b: 41 }
    |         ^
  42

Real OS threads: spawn/join, panic propagation, detach:

  $ cat > thr.va <<'VAEOF'
  > const thread = @import("thread")
  > var g: i32 = 0
  > fn main(): i32 {
  >     const h = thread.spawn(fn(x: i32): i32 { unsafe { g = 7 }
  >         return x + 1 }, [41])
  >     const before = unsafe { g }
  >     const r = h.join()
  >     if @is_error(r) { return 1 }
  >     if before != 0 { return 2 }
  >     if unsafe { g } != 7 { return 3 }
  >     return r
  > }
  > VAEOF
  $ timeout 10 ../../src/main.exe run thr.va; echo $?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> thr.va:2:8
    |
  2 | var g: i32 = 0
    |        ^^^
  42
  $ cat > thrpanic.va <<'VAEOF'
  > const thread = @import("thread")
  > fn main(): i32 {
  >     const h = thread.spawn(fn(x: i32): i32 { if x > 0 { panic("boom") }
  >         return x }, [42])
  >     const r = h.join()
  >     return if @is_error(r) { 42 } else { 1 }
  > }
  > VAEOF
  $ timeout 10 ../../src/main.exe run thrpanic.va; echo $?
  42
  $ cat > thrdetach.va <<'VAEOF'
  > const thread = @import("thread")
  > fn main(): i32 {
  >     const h = thread.spawn(fn(x: i32): i32 { while x > 0 { if x < 0 { break } }
  >         return x }, [42])
  >     h.detach()
  >     return 42
  > }
  > VAEOF
  $ timeout 10 ../../src/main.exe run thrdetach.va; echo $?
  42

Sequential spawn and join: join waits for the child thread to
actually exit before its stack and state are freed.

  $ cat > seq_spawn.va <<'VAEOF'
  > const thread = @import("thread")
  > fn one(): i32 { return 1 }
  > fn main(): i32 {
  >     var total = 0
  >     var i = 0
  >     while i < 200 {
  >         thread.scope {
  >             const h = thread.spawn(one)
  >             const r = h.join()
  >             if @is_error(r) { total = -1 } else { total = total + r }
  >         }
  >         i = i + 1
  >     }
  >     return total
  > }
  > VAEOF
  $ timeout 20 ../../src/main.exe run seq_spawn.va; echo $?
  200

Diamond imports deduplicated, imported type identity, dump loads imports:

  $ mkdir -p mod && cd mod
  $ cat > d.va <<'VAEOF'
  > pub var count: i32 = 0
  > pub struct S { pub x: i32 }
  > pub fn make(): S { return S { x: 42 } }
  > pub fn bump(): i32 { return unsafe { count = count + 1
  >     count } }
  > VAEOF
  $ printf 'const d = @import("./d.va")\npub fn via_b(): i32 { return d.bump() }\n' > b.va
  $ printf 'const d = @import("d.va")\npub fn via_c(): i32 { return d.bump() }\n' > c.va
  $ cat > main.va <<'VAEOF'
  > const b = @import("./b.va")
  > const c = @import("./c.va")
  > const d = @import("./d.va")
  > fn take(s: d.S): i32 { return s.x }
  > fn main(): i32 { const x = b.via_b()
  >     const y = c.via_c()
  >     if x * 10 + y != 12 { return 1 }
  >     return take(d.make()) }
  > VAEOF
  $ ../../../src/main.exe run main.va; echo $?
  42
  $ ../../../src/main.exe dump main.va > /dev/null; echo $?
  0
  $ cd ..

Comptime floats, block enforcement, comptime-if, test exclusion:

  $ cat > ct.va <<'VAEOF'
  > comptime const X = 1.5
  > const FLAG = true
  > comptime if FLAG {
  >     fn helper(): i32 { return 42 }
  > } else {
  >     fn helper(): i32 { return 1 }
  > }
  > fn pow2(comptime x: i32): i32 { return x * x }
  > fn mid(comptime x: i32): i32 { return pow2(x) + 18 }
  > fn main(): i32 {
  >     if X + X != 3.0 { return 1 }
  >     if mid(5) - 1 != 42 { return 2 }
  >     return helper()
  > }
  > test "bad" {
  >     const _x: i32 = "nope"
  > }
  > VAEOF
  $ ../../src/main.exe run ct.va; echo $?
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
     --> ct.va:11:8
     |
  11 |     if X + X != 3.0 { return 1 }
     |        ^^^^^^^^^^^^
  42
  $ cat > ctbad.va <<'VAEOF'
  > fn f(y: i32): i32 { return comptime { y + 1 } }
  > fn main(): i32 { return f(41) }
  > VAEOF
  $ ../../src/main.exe run ctbad.va 2>&1 | grep -c "not compile-time evaluable"; true
  1

Formatter trivia/spacing and invalid syntax:

  $ cat > fmt.va <<'VAEOF'
  > fn f( x:i32 ):i32{
  > const s="{ not a brace }"
  >  // } comment brace
  > const y=x+1
  > if y>0{return y}
  > return 0
  > }
  > fn main():i32{return f(41)}
  > VAEOF
  $ ../../src/main.exe fmt fmt.va && cat fmt.va
  fn f(x: i32): i32 {
      const s = "{ not a brace }"
      // } comment brace
      const y = x + 1
      if y > 0 { return y }
      return 0
  }
  fn main(): i32 {
      return f(41)
  }
  $ printf 'fn main(: i32 { return 42 }\n' > badfmt.va
  $ ../../src/main.exe fmt badfmt.va 2>/dev/null; echo $?
  1

Unused warnings and warning policy:

  $ cat > unused.va <<'VAEOF'
  > const LIMIT = 10
  > fn helper(unused_param: i32): i32 { return 42 }
  > fn main(): i32 { return 42 }
  > VAEOF
  $ ../../src/main.exe check unused.va 2>&1 | grep -c "error\[W0001\]"; true
  3
  $ ../../src/main.exe check -Wno-unused unused.va 2>&1 | grep -c W0001; true
  0
  $ ../../src/main.exe check -Werror unused.va 2>/dev/null; echo $?
  1

Out-parameter must-consume transfer:

  $ cat > outparam.va <<'VAEOF'
  > const thread = @import("thread")
  > fn produce(out: *thread.JoinHandle(i32)): void {
  >     unsafe { *out = thread.spawn(fn(): i32 { return 42 }) }
  > }
  > fn main(): i32 {
  >     var h = thread.spawn(fn(): i32 { return 1 })
  >     const r0 = h.join()
  >     if @is_error(r0) { return 0 }
  >     produce(&h)
  >     const r = h.join()
  >     return if (@is_error(r)) { 0 } else { r }
  > }
  > VAEOF
  $ ../../src/main.exe run outparam.va; echo $?
  42
  $ sed 's/r0 = h.join()/r0 = 0/' outparam.va > outleak.va
  $ ../../src/main.exe run outleak.va 2>&1 | grep -c "out-parameter"; true
  0

Package add/update/lockfile:

  $ mkdir -p pkgapp/src pkglib
  $ printf 'name = "pkglib"\nversion = "1.2.0"\nedition = "2026"\n[dependencies]\n' > pkglib/va.toml
  $ printf 'pub fn answer(): i32 { return 42 }\n' > pkglib/lib.va
  $ printf 'name = "pkgapp"\nversion = "0.1.0"\nedition = "2026"\n[dependencies]\n' > pkgapp/va.toml
  $ printf 'const pkglib = @import("pkglib")\nfn main(): i32 { return pkglib.answer() }\n' > pkgapp/src/main.va
  $ (cd pkgapp && ../../../src/main.exe add pkglib ../pkglib)
  added pkglib = { path = "../pkglib" }
  $ grep -c pkglib pkgapp/va.lock; true
  1
  $ (cd pkgapp && ../../../src/main.exe run src/main.va); echo $?
  42
  $ printf 'pub fn answer(): i32 { return 41 }\n' > pkglib/lib.va
  $ (cd pkgapp && ../../../src/main.exe check src/main.va 2>&1 | grep -c stale); true
  1
  $ (cd pkgapp && ../../../src/main.exe update > /dev/null && ../../../src/main.exe remove pkglib)
  removed pkglib

Debug info, sanitizer diagnostic, Windows link:

  $ printf 'fn helper(x: i32): i32 { const y = x + 1\n return y }\nfn main(): i32 { return helper(41) }\n' > dbg.va
  $ ../../src/main.exe dump --llvm dbg.va > dbg.ll
  $ grep -c DISubprogram dbg.ll; true
  2
  $ grep -c DILocalVariable dbg.ll; true
  2
  $ ../../src/main.exe build --sanitize address,leak -o dbgprog dbg.va && ./dbgprog; echo $?
  42
  $ ../../src/main.exe build --sanitize thread -o dbgprog dbg.va && ./dbgprog; echo $?
  42
  $ ../../src/main.exe build -t x86_64-windows -o dbg.exe dbg.va; echo $?
  0
