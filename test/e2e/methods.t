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
