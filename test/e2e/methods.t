Owner-qualified methods, compiler-owned backing, unsafe methods.

  $ cat > main.va <<'EOF'
  > const heap = @import("heap")
  > const collections = @import("collections")
  > const backdrop = @import("backdrop")
  > struct Counter { pub n: i32 }
  > pub fn Counter.bump(self: *Counter): void { self.n += 1
  >  return }
  > struct Other { pub n: i32 }
  > pub fn Other.bump(self: *Other): void { self.n += 10
  >  return }
  > fn main(): i32 {
  >  var c = Counter { n: 1 }
  >  var o = Other { n: 1 }
  >  c.bump()
  >  o.bump()
  >  var g = heap.gpa()
  >  const alloc = g.allocator()
  >  var list: collections.List(i32) = collections.List(i32).init(alloc)
  >  const r = list.push(7)
  >  if @is_error(r) { return 1 }
  >  const bd = backdrop.root()
  >  const raw = unsafe { bd.raw_node() }
  >  _ = raw
  >  return c.n + o.n + i32(list.len())
  > }
  > EOF
  $ ../../src/main.exe run main.va; echo exit=$?
  warning[W0019]: this `return` is the last statement of a function that returns nothing, so it does nothing; remove it
    --> main.va:6:2
    |
  6 |  return }
    |  ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns nothing, so it does nothing; remove it
    --> main.va:9:2
    |
  9 |  return }
    |  ^^^^^^
  exit=14

Backing names are not module members, same package or cross package:

  $ cat > backing.va <<'EOF'
  > const heap = @import("heap")
  > fn main(): i32 { var a = heap.arena(heap.page(), 128)
  >  if @is_error(a) { return 1 }
  >  var owned = a
  >  heap.arena_reset(&owned)
  >  return 0 }
  > EOF
  $ ../../src/main.exe check backing.va 2>&1 | grep -c "call it on its receiver as .reset()."; ../../src/main.exe check backing.va 2>/dev/null; echo exit=$?
  1
  exit=1

Unsafe method outside unsafe is rejected:

  $ cat > raw.va <<'EOF'
  > const backdrop = @import("backdrop")
  > fn main(): i32 { const bd = backdrop.root()
  >  const raw = bd.raw_node()
  >  _ = raw
  >  return 0 }
  > EOF
  $ ../../src/main.exe check raw.va 2>&1 | grep -c "unsafe method"; ../../src/main.exe check raw.va 2>/dev/null; echo exit=$?
  1
  exit=1

Legacy definitions warn, va fix converts unambiguous, leaves ambiguous:

  $ cat > legacy.va <<'EOF'
  > struct Arena { pub n: i32 }
  > pub(package) fn arena_reset(self: *Arena): void { self.n = 0
  >  return }
  > pub(package) fn reset_all(self: *Arena): void { self.n = 0
  >  return }
  > fn main(): i32 { var a = Arena { n: 1 }
  >  a.reset()
  >  return a.n }
  > EOF
  $ ../../src/main.exe check legacy.va 2>&1 | grep -c "legacy method definition"; ../../src/main.exe check legacy.va 2>/dev/null; echo exit=$?
  2
  exit=1
  $ ../../src/main.exe fix legacy.va >/dev/null 2>&1; grep -c "pub fn Arena.reset" legacy.va; grep -c "reset_all" legacy.va
  1
  1

Arbitrary associated names and field/method name sharing:

  $ cat > assoc.va <<'EOF'
  > struct Box { pub get: i64 }
  > pub fn Box.make(n: i64): Box { return Box { get: n } }
  > pub fn Box.value(self: Box): i64 { return self.get }
  > fn main(): i32 { const b = Box.make(42)
  >  if b.value() != 42 { return 1 }
  >  if b.get != 42 { return 2 }
  >  return 0 }
  > EOF
  $ ../../src/main.exe run assoc.va; echo exit=$?
  exit=0

Same-package direct backing call is rejected, not only cross-package:

  $ cat > same_pkg.va <<'EOF'
  > struct Arena { pub n: i32 }
  > pub fn Arena.reset(self: *Arena): void { self.n = 0
  >  return }
  > fn main(): i32 { var a = Arena { n: 1 }
  >  arena_reset(&a)
  >  return a.n }
  > EOF
  $ ../../src/main.exe check same_pkg.va 2>/dev/null; echo exit=$?
  exit=1

Method visibility: private is module-only, pub(package) is package-only,
pub crosses packages:

  $ mkdir -p pkg/src other
  $ cat > pkg/va.toml <<'TOML'
  > name = "pkg"
  > version = "0.1.0"
  > edition = "2026"
  > entry = "lib.va"
  > [dependencies]
  > TOML
  $ cat > pkg/lib.va <<'VA'
  > const inner = @import("./src/inner")
  > pub const Thing = inner.Thing
  > pub const make = inner.make
  > VA
  $ cat > pkg/src/inner.va <<'VA'
  > pub struct Thing { pub n: i32 }
  > pub fn make(): Thing { return Thing { n: 1 } }
  > fn Thing.secret(self: Thing): i32 { return self.n + 1 }
  > pub(package) fn Thing.packaged(self: Thing): i32 { return self.n + 2 }
  > pub fn Thing.open(self: Thing): i32 { return self.secret() + self.packaged() }
  > VA
  $ cat > pkg/src/use.va <<'VA'
  > const inner = @import("./inner")
  > pub fn go(): i32 { const t = inner.make()
  >  return t.packaged() }
  > VA
  $ ../../src/main.exe check pkg/src/use.va; echo exit=$?
  exit=0
  $ cat > pkg/src/bad.va <<'VA'
  > const inner = @import("./inner")
  > pub fn go(): i32 { const t = inner.make()
  >  return t.secret() }
  > VA
  $ ../../src/main.exe check pkg/src/bad.va 2>/dev/null; echo exit=$?
  exit=1
  $ cat > other/va.toml <<'TOML'
  > name = "other"
  > version = "0.1.0"
  > edition = "2026"
  > entry = "main.va"
  > [dependencies]
  > pkg = { path = "../pkg" }
  > TOML
  $ cat > other/main.va <<'VA'
  > const pkg = @import("pkg")
  > fn main(): i32 { const t = pkg.make()
  >  return t.open() }
  > VA
  $ ../../src/main.exe run other/main.va; echo exit=$?
  exit=5
  $ cat > other/badpkg.va <<'VA'
  > const pkg = @import("pkg")
  > fn main(): i32 { const t = pkg.make()
  >  return t.packaged() }
  > VA
  $ ../../src/main.exe check other/badpkg.va 2>/dev/null; echo exit=$?
  exit=1
  $ cat > other/badpriv.va <<'VA'
  > const pkg = @import("pkg")
  > fn main(): i32 { const t = pkg.make()
  >  return t.secret() }
  > VA
  $ ../../src/main.exe check other/badpriv.va 2>/dev/null; echo exit=$?
  exit=1
