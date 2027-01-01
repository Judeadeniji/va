Owner-qualified methods, compiler-owned backing, unsafe methods.

  $ cat > main.va <<'EOF'
  > const mem = @import("mem")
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
  >  var g = mem.heap.gpa()
  >  defer unsafe { _ = g.deinit() }
  >  const alloc = g.allocator()
  >  var list: collections.List(i32) = collections.List(i32).init(alloc)
  >  defer unsafe { list.deinit() }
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
  > const mem = @import("mem")
  > fn main(): i32 { var a = mem.heap.arena(mem.heap.page(), 128)
  >  if @is_error(a) { return 1 }
  >  var owned = a
  >  mem.heap.arena_reset(&owned)
  >  unsafe { owned.deinit() }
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

Removed `pub(package)` spelling errors plainly; va check --fix converts an
unambiguous legacy method, leaves ambiguous:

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
  $ ../../src/main.exe check legacy.va 2>&1 | grep -c "does not exist"; ../../src/main.exe check legacy.va 2>/dev/null; echo exit=$?
  2
  exit=1
  $ ../../src/main.exe check --fix legacy.va >/dev/null 2>&1; grep -c "pub fn Arena.reset" legacy.va; grep -c "reset_all" legacy.va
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

Method visibility: unmarked is module-only, pub crosses modules and
packages (the entry controls what other packages can name):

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
  > pub fn Thing.packaged(self: Thing): i32 { return self.n + 2 }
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
  exit=0

Inferred generic instantiation keeps its methods: a binding from an
imported plain function returning a generic type, and from an alias
constructor, resolves receiver methods with no annotation.

  $ cat > inferred.va <<'EOF'
  > const fs = @import("fs")
  > const io = @import("io")
  > const mem = @import("mem")
  > const backdrop = @import("backdrop")
  > const collections = @import("collections")
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     var gpa = mem.heap.gpa()
  >     defer unsafe { _ = gpa.deinit() }
  >     const alloc = gpa.allocator()
  >     var content = fs.read_file(bd, alloc, "./inferred.va")?
  >     defer unsafe { content.deinit() }
  >     var bytes = collections.Bytes.init(alloc)
  >     defer unsafe { bytes.deinit() }
  >     bytes.push(u8(65))?
  >     var out = io.stdout()
  >     out.write_all(bd, bytes.view())?
  >     _ = content.view()
  > }
  > EOF
  $ ../../src/main.exe run inferred.va
  A

Imported helper module: generic return, struct field receiver, and
destructured bindings keep their methods.

  $ cat > helpers.va <<'EOF'
  > const collections = @import("collections")
  > const mem = @import("mem")
  > pub struct Holder {
  >     pub xs: collections.List(u8)
  > }
  > pub fn make_holder(alloc: mem.Allocator): Holder {
  >     return Holder { xs: collections.Bytes.init(alloc) }
  > }
  > pub fn make_list(alloc: mem.Allocator): collections.List(u8) | mem.AllocError {
  >     return collections.Bytes.init(alloc)
  > }
  > EOF
  $ cat > inferred2.va <<'EOF'
  > const helpers = @import("./helpers")
  > const mem = @import("mem")
  > fn main(): void | error {
  >     var gpa = mem.heap.gpa()
  >     defer unsafe { _ = gpa.deinit() }
  >     const alloc = gpa.allocator()
  >     var holder = helpers.make_holder(alloc)
  >     defer unsafe { holder.xs.deinit() }
  >     holder.xs.push(u8(1))?
  >     var [xs, n] = [helpers.make_list(alloc)?, i32(2)]
  >     defer unsafe { xs.deinit() }
  >     xs.push(u8(2))?
  >     _ = n
  > }
  > EOF
  $ ../../src/main.exe check inferred2.va; echo exit=$?
  exit=0

Unknown method on an inferred instantiation names the type in source
form, with its package, and no internal hash.

  $ cat > inferred_bad.va <<'EOF'
  > const collections = @import("collections")
  > const mem = @import("mem")
  > fn main(): void | error {
  >     var gpa = mem.heap.gpa()
  >     defer unsafe { _ = gpa.deinit() }
  >     var xs = collections.Bytes.init(gpa.allocator())
  >     defer unsafe { xs.deinit() }
  >     xs.nope()
  > }
  > EOF
  $ ../../src/main.exe check inferred_bad.va 2>&1 | grep -o "type collections.List(u8) has no field .nope."
  type collections.List(u8) has no field `nope`

A private field call reports the private field once, with no stacked
arity or argument errors after it.

  $ cat > private_call.va <<'EOF'
  > const collections = @import("collections")
  > const mem = @import("mem")
  > fn main(): void | error {
  >     var gpa = mem.heap.gpa()
  >     defer unsafe { _ = gpa.deinit() }
  >     const alloc = gpa.allocator()
  >     var xs = collections.Bytes.init(alloc)
  >     defer unsafe {
  >         alloc.free(xs)
  >         xs.deinit()
  >     }
  > }
  > EOF
  $ ../../src/main.exe check private_call.va 2>&1 | grep -c "error\["
  1
  $ ../../src/main.exe check private_call.va 2>&1 | grep -o "field .free. of .Allocator. is not .pub."
  field `free` of `Allocator` is not `pub`

Owner-head binders, specialization, and inference.

  $ cat > spec.va <<'EOF'
  > pub fn Box(T: type): type { return struct { pub value: T } }
  > pub fn Box(T: type).get(self: Box(T)): T { return self.value }
  > pub fn Box(u8).get(self: Box(u8)): u8 { return self.value + 1 }
  > pub fn Box(T: type).make(value: T): Box(T) { return { value: value } }
  > pub fn Box(u8).make(value: u8): Box(u8) { return { value: value + 1 } }
  > fn main(): i32 {
  >     const b = Box(u8).make(39)
  >     const c = Box(i32).make(1)
  >     return i32(b.get()) + c.get()
  > }
  > EOF
  $ ../../src/main.exe run spec.va; echo exit=$?
  exit=42

  $ cat > infer.va <<'EOF'
  > struct Counter { pub n: i32 }
  > pub fn Counter.add(U: type, self: *Counter, value: U): i32 { _ = value
  >     return self.n + 2 }
  > pub fn Counter.make(U: type, self: Counter): U { _ = self
  >     return 40 }
  > fn main(): i32 {
  >     var c = Counter { n: 0 }
  >     const x: i32 = c.make()
  >     return c.add(2) + x
  > }
  > EOF
  $ ../../src/main.exe run infer.va; echo exit=$?
  exit=42

Definition and call diagnostics name the fix.

  $ cat > old_spelling.va <<'EOF'
  > pub fn Box(T: type): type { return struct { pub value: T } }
  > pub fn Box(T).get(T: type, self: Box(T)): T { return self.value }
  > fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check old_spelling.va 2>&1 | grep -o ".T. is declared in the owner now; write .Box(T: type).get. and remove .T: type. from the parameters (or run .va check --fix.)"
  `T` is declared in the owner now; write `Box(T: type).get` and remove `T: type` from the parameters (or run `va check --fix`)
  $ ../../src/main.exe check --fix old_spelling.va >/dev/null 2>&1; grep -o "Box(T: type).get(self: Box(T))" old_spelling.va
  Box(T: type).get(self: Box(T))

  $ cat > const_mut.va <<'EOF'
  > struct Counter { pub n: i32 }
  > pub fn Counter.bump(self: *Counter): void { self.n += 1
  >     return }
  > fn main(): i32 { const c = Counter { n: 41 }
  >     c.bump()
  >     return c.n }
  > EOF
  $ ../../src/main.exe check const_mut.va 2>&1 | grep -o ".bump. takes a pointer receiver and may mutate .c., but .c. is a .const. binding; declare it .var c. if it should change"
  `bump` takes a pointer receiver and may mutate `c`, but `c` is a `const` binding; declare it `var c` if it should change

  $ cat > overlap.va <<'EOF'
  > pub fn Pair(A: type, B: type): type { return struct { pub first: A, pub second: B } }
  > pub fn Pair(i32, B: type).m(self: Pair(i32, B)): i32 { return 1 }
  > pub fn Pair(A: type, str).m(self: Pair(A, str)): i32 { return 2 }
  > fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check overlap.va 2>&1 | grep -o "both match .Pair(i32, str)."
  both match `Pair(i32, str)`

  $ cat > explicit.va <<'EOF'
  > pub fn Box(T: type): type { return struct { pub value: T } }
  > pub fn Box(T: type).map(U: type, self: Box(T), f: fn(value: T): U): Box(U) { return { value: f(self.value) } }
  > fn main(): i32 { const b: Box(i32) = { value: 41 }
  >     const c = b.map(i64, fn(value: i32): i64 { return i64(value) + 1 })
  >     return i32(c.value) }
  > EOF
  $ ../../src/main.exe check explicit.va 2>&1 | grep -o "type arguments are not passed at the call site; .U. is inferred from the arguments, or annotate the binding"
  type arguments are not passed at the call site; `U` is inferred from the arguments, or annotate the binding
