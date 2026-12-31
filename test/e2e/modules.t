User modules: @import relative file and directory index.va, private
members rejected, cycles rejected. Comptime const array lengths and
uniform return inference (private and pub, mutual recursion).

  $ printf 'pub fn answer(): i32 { return 42 }\n' > helper.va
  $ cat > main.va <<'EOF'
  > const helper = @import("helper.va")
  > fn main(): i32 { return helper.answer() }
  > EOF
  $ ../../src/main.exe run main.va; echo exit=$?
  exit=42
  $ mkdir -p pkg
  $ printf 'pub fn answer(): i32 { return 41 }\nfn secret(): i32 { return 1 }\n' > pkg/index.va
  $ cat > main2.va <<'EOF'
  > const pkg = @import("pkg")
  > fn main(): i32 { return pkg.answer() + 1 }
  > EOF
  $ ../../src/main.exe run main2.va; echo exit=$?
  exit=42
  $ cat > main3.va <<'EOF'
  > const pkg = @import("pkg")
  > fn main(): i32 { return pkg.secret() }
  > EOF
  $ ../../src/main.exe run main3.va 2>&1 | head -1
  error[E0202]: `secret` is not `pub` in module `pkg`, so it cannot be used here. Mark it `pub` in that module if it should be shared
  $ cat > arrlen.va <<'EOF'
  > comptime const N: usize = 3
  > fn main(): i32 {
  >     var a: [N]i32 = [1, 2, 3]
  >     return a[2]
  > }
  > EOF
  $ ../../src/main.exe run arrlen.va; echo exit=$?
  warning[W0022]: `a` is declared with `var` but never changed; use `const` so readers know it stays put
    --> arrlen.va:3:9
    |
  3 |     var a: [N]i32 = [1, 2, 3]
    |         ^
  exit=3
  $ cat > infer.va <<'EOF'
  > pub fn f() { return 42 }
  > fn even(n: i32) { return if n == 0 { true } else { odd(n - 1) } }
  > fn odd(n: i32) { return if n == 0 { false } else { even(n - 1) } }
  > fn main(): i32 { return if even(10) { f() } else { 0 } }
  > EOF
  $ ../../src/main.exe run infer.va; echo exit=$?
  exit=42
  $ cat > ns.va <<'EOF'
  > struct Foo { x: i32 }
  > fn Foo(): i32 { return 42 }
  > fn main(): i32 {
  >     var f: Foo = Foo { x: 1 }
  >     return Foo() + f.x - 1
  > }
  > EOF
  $ ../../src/main.exe run ns.va; echo exit=$?
  warning[W0022]: `f` is declared with `var` but never changed; use `const` so readers know it stays put
    --> ns.va:4:9
    |
  4 |     var f: Foo = Foo { x: 1 }
    |         ^
  exit=42
  $ cat > point.va <<'EOF'
  > pub struct Point {
  >     pub x: i32
  >     y: i32
  > }
  > pub fn make(): Point { return Point { x: 1, y: 41 } }
  > EOF
  $ cat > usepoint.va <<'EOF'
  > const point = @import("point.va")
  > fn main(): i32 {
  >     var p = point.make()
  >     return p.x + p.y
  > }
  > EOF
  $ ../../src/main.exe run usepoint.va 2>&1 | head -1
  error[E0202]: field `y` of `Point` is not `pub`, so it can only be used inside its own package. Mark the field `pub` if it should be shared
  $ printf 'pub const helper = @import("helper.va")\n' > reexport.va
  $ cat > main4.va <<'EOF'
  > const re = @import("reexport.va")
  > fn main(): i32 { return re.helper.answer() }
  > EOF
  $ ../../src/main.exe run main4.va; echo exit=$?
  exit=42
  $ cat > badimport.va <<'EOF'
  > const nope = @import("does/not/exist")
  > fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check badimport.va 2>&1; true
  error[W0001]: unused import `nope`
    --> badimport.va:1:7
    |
  1 | const nope = @import("does/not/exist")
    |       ^^^^
  error[E0202]: unknown import "does/not/exist" from badimport.va: no such file, manifest dependency, [alias] target, or stdlib package. Check the path, or declare it in va.toml
    --> badimport.va:1:22
    |
  1 | const nope = @import("does/not/exist")
    |                      ^^^^^^^^^^^^^^^^
  $ mkdir -p dep app/src
  $ printf 'pub fn value(): i32 { return 7 }\n' > dep/lib.va
  $ cat > app/va.toml <<'EOF'
  > name = "app"
  > version = "0.1.0"
  > [dependencies]
  > dep = { path = "../dep" }
  > EOF
  $ cat > app/src/main.va <<'EOF'
  > const dep = @import("dep")
  > fn main(): i32 { return dep.value() }
  > EOF
  $ ../../src/main.exe run app/src/main.va; echo exit=$?
  exit=7
  $ printf 'pub comptime const N = 41\n' > cta.va
  $ cat > ctmain.va <<'EOF2'
  > const a = @import("./cta")
  > comptime const N = a.N + 1
  > fn main(): i32 { return N }
  > EOF2
  $ ../../src/main.exe run ctmain.va; echo exit=$?
  exit=42
  $ printf 'pub struct P { pub x: i32 }\npub fn make(): P { return P { x: 42 } }\n' > na.va
  $ printf 'pub struct P { x: i32 }\npub fn take(p: P): i32 { return p.x }\n' > nb.va
  $ cat > nmain.va <<'EOF2'
  > const a = @import("./na")
  > const b = @import("./nb")
  > fn main(): i32 { return b.take(a.make()) }
  > EOF2
  $ ../../src/main.exe run nmain.va 2>&1 | head -1
  error[E0303]: argument type mismatch: expected nb.P, found na.P
  $ printf 'const a = @import("./na")\npub fn take(p: a.P): i32 { return p.x }\n' > nb2.va
  $ cat > nmain2.va <<'EOF2'
  > const a = @import("./na")
  > const b = @import("./nb2")
  > fn main(): i32 { return b.take(a.make()) }
  > EOF2
  $ ../../src/main.exe run nmain2.va; echo exit=$?
  exit=42
  $ printf 'const b = @import("./cyb")\npub fn f(): i32 { return b.g() }\n' > cya.va
  $ printf 'const a = @import("./cya")\npub fn g(): i32 { return 42 }\n' > cyb.va
  $ cat > cymain.va <<'EOF2'
  > const a = @import("./cya")
  > fn main(): i32 { return a.f() }
  > EOF2
  $ ../../src/main.exe run cymain.va 2>&1 | head -1
  error[E0203]: these files import each other in a circle involving $TESTCASE_ROOT/cya.va. Break the circle by moving the shared code into a third file
  $ mkdir -p amb
  $ printf 'pub fn v(): i32 { return 1 }\n' > amb.va
  $ printf 'pub fn v(): i32 { return 42 }\n' > amb/index.va
  $ cat > ambmain.va <<'EOF2'
  > const amb = @import("./amb")
  > fn main(): i32 { return amb.v() }
  > EOF2
  $ ../../src/main.exe run ambmain.va 2>&1 | head -1
  error[E0202]: import "./amb" is ambiguous: both $TESTCASE_ROOT/amb.va and $TESTCASE_ROOT/amb/index.va exist. Remove or rename one of them, or import the file by its full path
  $ mkdir -p sa sb
  $ printf 'pub struct P { pub x: i32 }\npub fn make(): P { return P { x: 40 } }\n' > sa/p.va
  $ printf 'pub struct P { pub x: i64, pub y: i64 }\npub fn make(): P { return P { x: 1, y: 2 } }\n' > sb/p.va
  $ cat > smain.va <<'EOF2'
  > const a = @import("sa/p")
  > const b = @import("sb/p")
  > fn main(): i32 {
  >     const pa = a.make()
  >     const pb = b.make()
  >     return pa.x + i32(pb.y)
  > }
  > EOF2
  $ ../../src/main.exe run smain.va; echo exit=$?
  exit=42
  $ printf 'pub comptime const N: i32 = 40\npub comptime const ARR = [1, 2]\npub comptime const REC = { x: 2 }\npub struct P { pub x: i32, y: i64 }\n' > klib.va
  $ printf 'const lib = @import("klib")\npub comptime const M: i32 = lib.N + 1\npub const lib2 = lib\n' > kmid.va
  $ cat > kmain.va <<'EOF2'
  > const lib = @import("klib")
  > const mid = @import("kmid")
  > fn f(comptime n: usize): usize {
  >     return n
  > }
  > fn main(): i32 {
  >     return i32(f(@size_of(lib.P))) + lib.ARR[1] + lib.REC.x + mid.M + mid.lib2.N - 59
  > }
  > EOF2
  $ ../../src/main.exe run kmain.va; echo exit=$?
  exit=42
  $ ../../src/main.exe run ambmain.va 2>&1 | wc -l
  5

Deep re-export chains resolve types, variants, and record literals to
the defining module; private members stay private through the chain:

  $ printf 'pub enum Color { Red, Green }\npub struct P { pub x: i32 }\nconst secret: i32 = 1\n' > dbase.va
  $ printf 'pub const b = @import("./dbase")\n' > dmid1.va
  $ printf 'pub const m = @import("./dmid1")\n' > dmid2.va
  $ cat > dmain.va <<'EOF2'
  > const top = @import("./dmid2")
  > fn main(): i32 {
  >     var p: top.m.b.P = top.m.b.P { x: 40 }
  >     var c: top.m.b.Color = top.m.b.Color.Green
  >     if c == top.m.b.Color.Green {
  >         return p.x + 2
  >     }
  >     return p.x
  > }
  > EOF2
  $ ../../src/main.exe run dmain.va; echo exit=$?
  warning[W0022]: `p` is declared with `var` but never changed; use `const` so readers know it stays put
    --> dmain.va:3:9
    |
  3 |     var p: top.m.b.P = top.m.b.P { x: 40 }
    |         ^
  warning[W0022]: `c` is declared with `var` but never changed; use `const` so readers know it stays put
    --> dmain.va:4:9
    |
  4 |     var c: top.m.b.Color = top.m.b.Color.Green
    |         ^
  exit=42
  $ printf 'const top = @import("./dmid2")\nfn main(): i32 { return top.m.b.secret }\n' > dpriv.va
  $ ../../src/main.exe check dpriv.va 2>&1 | grep -c 'is not `pub`'; true
  1

Audit round 3: private types stay private through re-exports, re-exported
comptime consts work as array lengths, switch patterns resolve through
re-exports and aliases, and same-name imported types can nest:

  $ printf 'struct Hidden { pub x: i32 }\npub struct P { pub x: i32 }\npub enum PubColor { Red, Green }\npub type C = PubColor\npub comptime const N: usize = 3\n' > alib.va
  $ printf 'pub const lib = @import("alib")\n' > amid.va
  $ printf 'const mid = @import("amid")\nfn main(): i32 { var h: mid.lib.Hidden = mid.lib.Hidden { x: 42 }\n    return h.x }\n' > apriv.va
  $ ../../src/main.exe check apriv.va 2>&1 | grep -c 'is not `pub`'; true
  2
  $ cat > amain.va <<'EOF2'
  > const mid = @import("amid")
  > const lib = @import("alib")
  > fn main(): i32 {
  >     var a: [mid.lib.N]i32 = [40, 1, 1]
  >     const c = mid.lib.PubColor.Green
  >     switch c {
  >         case lib.C.Green { return a[0] + a[1] + a[2] }
  >         case lib.C.Red { return 1 }
  >     }
  >     return 0
  > }
  > EOF2
  $ ../../src/main.exe run amain.va 2>/dev/null; echo exit=$?
  exit=1
  $ mkdir -p aa ab
  $ printf 'pub struct P { pub x: i32 }\n' > aa/p.va
  $ printf 'const a = @import("../aa/p")\npub struct P { pub inner: a.P, pub y: i32 }\npub fn make(): P { return P { inner: a.P { x: 40 }, y: 2 } }\n' > ab/p.va
  $ printf 'const b = @import("ab/p")\nfn main(): i32 { const v = b.make()\n    return v.inner.x + v.y }\n' > anmain.va
  $ ../../src/main.exe run anmain.va; echo exit=$?
  exit=42
  $ printf 'fn main(): i32 { _ = {}\n    return 42 }\n' > aempty.va
  $ ../../src/main.exe run aempty.va; echo exit=$?
  exit=42

Cross-module type functions: qualified calls, re-exported generics,
generic methods, diamond identity, private template rejection:

  $ cat > genlib.va <<'EOF2'
  > fn secret(T: type, a: T): T { return a }
  > pub fn max(T: type, a: T, b: T): T {
  >     if a > b { return a }
  >     return b
  > }
  > pub fn List(T: type): type {
  >     return struct { pub items: []T, pub len: usize }
  > }
  > pub fn total(T: type, self: List(T)): usize { return secret(usize, self.len) }
  > pub fn take(xs: List(i32)): usize { return xs.total() }
  > EOF2
  $ printf 'pub const lib = @import("./genlib")\n' > genre.va
  $ cat > genmain.va <<'EOF2'
  > const g = @import("./genlib")
  > const re = @import("./genre")
  > const IntList = re.lib.List(i32)
  > fn main(): i32 {
  >     var xs: IntList = { items: [40, 2], len: 2 }
  >     var ys: g.List(i32) = { items: [1], len: 1 }
  >     return g.max(i32, 40, 2) + i32(xs.total() + ys.total() + g.take(xs) + re.lib.take(ys)) - 4
  > }
  > EOF2
  $ ../../src/main.exe run genmain.va; echo exit=$?
  exit=42
  $ cat > genpriv.va <<'EOF2'
  > const g = @import("./genlib")
  > fn main(): i32 { return g.secret(i32, 42) }
  > EOF2
  $ ../../src/main.exe check genpriv.va 2>&1 | head -1
  error[E0202]: `secret` is not `pub` in module `./genlib`, so it cannot be used here. Mark it `pub` in that module if it should be shared

Cross-module concrete methods: value and pointer self resolve in the
defining module; private methods stay private:

  $ cat > counter.va <<'EOF2'
  > pub struct Counter { pub n: i32 }
  > pub fn make(start: i32): Counter { return Counter { n: start } }
  > pub fn value(self: Counter): i32 { return self.n }
  > pub fn bump(self: *Counter, by: i32): void { self.n = self.n + by
  >     return }
  > fn hidden(self: Counter): i32 { return self.n }
  > EOF2
  $ cat > cmain.va <<'EOF2'
  > const counter = @import("./counter")
  > fn main(): i32 {
  >     var c = counter.make(40)
  >     c.bump(2)
  >     return c.value()
  > }
  > EOF2
  $ ../../src/main.exe run cmain.va; echo exit=$?
  exit=42
  $ cat > cpriv.va <<'EOF2'
  > const counter = @import("./counter")
  > fn main(): i32 { var c = counter.make(42)
  >     return c.hidden() }
  > EOF2
  $ ../../src/main.exe check cpriv.va 2>&1 | head -1
  error[E0203]: type counter.Counter has no field `hidden`

Single-item re-exports alias the original declaration: identity for
structs, error enums, aliases, generics, type functions, comptime
aggregates, methods, rename, chain, and diamond; no widening:

  $ cat > rinner.va <<'EOF2'
  > pub struct Point { pub x: i32, pub y: i32 }
  > pub fn Point.sum(self: Point): i32 { return self.x + self.y }
  > pub fn answer(): i32 { return 42 }
  > pub comptime const REC = { x: 20, y: 22 }
  > pub comptime const K: usize = 3
  > pub enum(error) Bad { Nope, Worse }
  > pub type Meters = f64
  > pub fn max(T: type, a: T, b: T): T { if a > b { return a } return b }
  > pub fn List(T: type): type { return struct { pub len: usize } }
  > EOF2
  $ cat > rentry.va <<'EOF2'
  > const inner = @import("./rinner")
  > pub const Point = inner.Point
  > pub const Pt = inner.Point
  > pub const answer = inner.answer
  > pub const REC = inner.REC
  > pub const K = inner.K
  > pub const Bad = inner.Bad
  > pub const Meters = inner.Meters
  > pub const max = inner.max
  > pub const List = inner.List
  > EOF2
  $ cat > router.va <<'EOF2'
  > const e = @import("./rentry")
  > pub const Point = e.Point
  > pub const answer = e.answer
  > pub const max = e.max
  > EOF2
  $ cat > rmain.va <<'EOF2'
  > const e = @import("./rentry")
  > const o = @import("./router")
  > const inner = @import("./rinner")
  > fn fail(): i32 | e.Bad { return e.Bad.Nope }
  > fn main(): i32 {
  >     const p: e.Pt = inner.Point { x: 20, y: 22 }
  >     const q: inner.Point = o.Point { x: 1, y: 1 }
  >     const m: e.Meters = 1.5
  >     var arr: [e.K]i32 = [40, 1, 1]
  >     const xs: e.List(i32) = { len: 1 }
  >     var total = p.sum() + q.x + arr[0] + e.REC.x + e.max(i32, 1, 2)
  >     total = total + o.max(i32, 1, 2) + i32(xs.len) - 68
  >     if m > 1.0 { total = total + 1 }
  >     const v = fail()
  >     if @is_error(v) {
  >         switch v {
  >             case inner.Bad.Nope { total = total + 1 }
  >             case e.Bad.Worse { total = total + 100 }
  >         }
  >     }
  >     return total + e.answer() + o.answer() - 84
  > }
  > EOF2
  $ ../../src/main.exe run rmain.va; echo exit=$?
  warning[W0022]: `arr` is declared with `var` but never changed; use `const` so readers know it stays put
    --> rmain.va:9:9
    |
  9 |     var arr: [e.K]i32 = [40, 1, 1]
    |         ^^^
  exit=42
  $ printf 'fn secret(): i32 { return 42 }\n' > rsecret.va
  $ printf 'const s = @import("./rsecret")\npub const secret = s.secret\n' > rwiden.va
  $ ../../src/main.exe check rwiden.va 2>&1 | grep -o 'error\[E0202\].*not `pub`.*' | head -1
  error[E0202]: `secret` is not `pub` in module `./rsecret`, so it cannot be used here. Mark it `pub` in that module if it should be shared
