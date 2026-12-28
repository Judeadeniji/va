User modules: @import relative file and directory index.va, private
members rejected, cycles rejected. Comptime const array lengths and
uniform return inference (private and pub, mutual recursion).

  $ printf 'pub fn answer(): i32 { 42 }\n' > helper.va
  $ cat > main.va <<'EOF'
  > const helper = @import("helper.va")
  > fn main(): i32 { helper.answer() }
  > EOF
  $ ../../src/main.exe run main.va; echo exit=$?
  exit=42
  $ mkdir -p pkg
  $ printf 'pub fn answer(): i32 { 41 }\nfn secret(): i32 { 1 }\n' > pkg/index.va
  $ cat > main2.va <<'EOF'
  > const pkg = @import("pkg")
  > fn main(): i32 { pkg.answer() + 1 }
  > EOF
  $ ../../src/main.exe run main2.va; echo exit=$?
  exit=42
  $ cat > main3.va <<'EOF'
  > const pkg = @import("pkg")
  > fn main(): i32 { pkg.secret() }
  > EOF
  $ ../../src/main.exe run main3.va 2>&1 | head -1
  error[E0202]: `secret` is private to module `pkg`, so it cannot be used here. Mark it `pub` in that module if it should be shared
  $ cat > arrlen.va <<'EOF'
  > comptime const N: usize = 3
  > fn main(): i32 {
  >     var a: [N]i32 = [1, 2, 3]
  >     a[2]
  > }
  > EOF
  $ ../../src/main.exe run arrlen.va; echo exit=$?
  exit=3
  $ cat > infer.va <<'EOF'
  > pub fn f() { 42 }
  > fn even(n: i32) { if n == 0 { true } else { odd(n - 1) } }
  > fn odd(n: i32) { if n == 0 { false } else { even(n - 1) } }
  > fn main(): i32 { if even(10) { f() } else { 0 } }
  > EOF
  $ ../../src/main.exe run infer.va; echo exit=$?
  exit=42
  $ cat > ns.va <<'EOF'
  > struct Foo { x: i32 }
  > fn Foo(): i32 { 42 }
  > fn main(): i32 {
  >     var f: Foo = Foo { x: 1 }
  >     Foo() + f.x - 1
  > }
  > EOF
  $ ../../src/main.exe run ns.va; echo exit=$?
  exit=42
  $ cat > point.va <<'EOF'
  > pub struct Point {
  >     pub x: i32
  >     y: i32
  > }
  > pub fn make(): Point { Point { x: 1, y: 41 } }
  > EOF
  $ cat > usepoint.va <<'EOF'
  > const point = @import("point.va")
  > fn main(): i32 {
  >     var p = point.make()
  >     p.x + p.y
  > }
  > EOF
  $ ../../src/main.exe run usepoint.va 2>&1 | head -1
  error[E0202]: field `y` of `Point` is private, so it cannot be read here. Mark the field `pub` if it should be shared
  $ printf 'pub const helper = @import("helper.va")\n' > reexport.va
  $ cat > main4.va <<'EOF'
  > const re = @import("reexport.va")
  > fn main(): i32 { re.helper.answer() }
  > EOF
  $ ../../src/main.exe run main4.va; echo exit=$?
  exit=42
  $ cat > badimport.va <<'EOF'
  > const nope = @import("does/not/exist")
  > fn main(): i32 { 0 }
  > EOF
  $ ../../src/main.exe check badimport.va 2>&1 | head -1
  error[E0202]: unknown import "does/not/exist" from badimport.va: no such file, manifest dependency, or stdlib package
  $ mkdir -p dep/src app/src
  $ printf 'pub fn value(): i32 { 7 }\n' > dep/src/lib.va
  $ cat > app/va.toml <<'EOF'
  > name = "app"
  > version = "0.1.0"
  > [dependencies]
  > dep = { path = "../dep" }
  > EOF
  $ cat > app/src/main.va <<'EOF'
  > const dep = @import("dep")
  > fn main(): i32 { dep.value() }
  > EOF
  $ ../../src/main.exe run app/src/main.va; echo exit=$?
  exit=7
