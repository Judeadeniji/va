Reachability (Option B): build roots at entry points, check roots at
every own-package declaration, dependencies are lazy. An unreached
broken dependency function does not block the importer; using it
does. --check-deps restores eager dependency checking.

  $ mkdir -p dep app
  $ cat > dep/va.toml <<'EOF'
  > name = "dep"
  > entry = "lib.va"
  > EOF
  $ cat > dep/lib.va <<'EOF'
  > pub fn answer(): i32 { return 42 }
  > pub fn broken(): i32 { return nope }
  > EOF
  $ cat > app/va.toml <<'EOF'
  > name = "app"
  > entry = "main.va"
  > [dependencies]
  > dep = { path = "../dep" }
  > EOF
  $ cat > app/main.va <<'EOF'
  > const dep = @import("dep")
  > fn main(): i32 { return dep.answer() }
  > EOF
  $ ../../src/main.exe run app/main.va; echo exit=$?
  exit=42
  $ ../../src/main.exe check app/main.va; echo exit=$?
  exit=0
  $ ../../src/main.exe check --check-deps app/main.va 2>&1 | grep -c 'not defined'; true
  1
  $ cat > app/main.va <<'EOF'
  > const dep = @import("dep")
  > fn main(): i32 { return dep.broken() }
  > EOF
  $ ../../src/main.exe check app/main.va 2>&1 | grep -c 'not defined'; true
  1

Broken unused own code builds but fails check:

  $ cat > app/main.va <<'EOF'
  > pub fn unused(): i32 { return nope }
  > fn main(): i32 { return 42 }
  > EOF
  $ ../../src/main.exe run app/main.va; echo exit=$?
  exit=42
  $ ../../src/main.exe check app/main.va 2>&1 | grep -c 'not defined'; true
  1

Unused dependency import is resolved but not loaded; a missing one
still errors:

  $ cat > app/main.va <<'EOF'
  > const dep = @import("dep")
  > fn main(): i32 { return 42 }
  > EOF
  $ ../../src/main.exe build app/main.va -o app-bin 2>&1 | grep -c 'not defined'; true
  0
  $ cat > app/main.va <<'EOF'
  > const missing = @import("does-not-exist")
  > fn main(): i32 { return 42 }
  > EOF
  $ ../../src/main.exe build app/main.va -o app-bin 2>&1 | head -1
  error[E0202]: unknown import "does-not-exist" from app/main.va: no such file, manifest dependency, [alias] target, or stdlib package. Check the path, or declare it in va.toml

Methods, associated constructors, and templates are reached by name
through the defining module:

  $ cat > dep/lib.va <<'EOF'
  > pub struct Box { pub value: i32 }
  > pub fn Box.make(value: i32): Box { return Box { value: value } }
  > pub fn Box.get(self: Box): i32 { return self.value }
  > pub fn Box.broken(self: Box): i32 { return nope }
  > pub fn twice(T: type, x: T): T { return x + x }
  > EOF
  $ cat > app/main.va <<'EOF'
  > const dep = @import("dep")
  > fn main(): i32 { return dep.twice(i32, dep.Box.make(21).get()) }
  > EOF
  $ ../../src/main.exe run app/main.va; echo exit=$?
  exit=42

Diamond demand unions: two own helpers reach different dependency
members, both load:

  $ cat > dep/lib.va <<'EOF'
  > pub fn a(): i32 { return 20 }
  > pub fn b(): i32 { return 22 }
  > pub fn broken(): i32 { return nope }
  > EOF
  $ cat > app/helper.va <<'EOF'
  > const dep = @import("dep")
  > pub fn from_a(): i32 { return dep.a() }
  > pub fn from_b(): i32 { return dep.b() }
  > EOF
  $ cat > app/main.va <<'EOF'
  > const helper = @import("./helper")
  > fn main(): i32 { return helper.from_a() + helper.from_b() }
  > EOF
  $ ../../src/main.exe run app/main.va; echo exit=$?
  exit=42

Allocator vtable dispatch and container growth are reached through
the values that carry them:

  $ cat > app/main.va <<'EOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn main(): i32 {
  >     var gpa = mem.heap.gpa()
  >     defer unsafe { _ = gpa.deinit() }
  >     const alloc = gpa.allocator()
  >     var xs = collections.List(i32).init(alloc)
  >     defer unsafe { xs.deinit() }
  >     const a = xs.push(40)
  >     const b = xs.push(2)
  >     if @is_error(a) || @is_error(b) { return 1 }
  >     const total = xs.view()[0] + xs.view()[1]
  >     return total
  > }
  > EOF
  $ ../../src/main.exe run app/main.va; echo exit=$?
  exit=42

Own global initializers always run; a dependency global runs only
when reached:

  $ cat > dep/lib.va <<'EOF'
  > pub var state = 40
  > pub fn read(): i32 { return unsafe { state } }
  > pub fn broken(): i32 { return nope }
  > EOF
  $ cat > app/main.va <<'EOF'
  > const dep = @import("dep")
  > var own = 2
  > fn main(): i32 { return dep.read() + unsafe { own } }
  > EOF
  $ ../../src/main.exe run app/main.va; echo exit=$?
  exit=42

Structured concurrency targets are reached:

  $ cat > app/main.va <<'EOF'
  > const thread = @import("thread")
  > fn work(): i32 { return 42 }
  > fn main(): i32 {
  >     var result = 0
  >     thread.scope {
  >         result = work()
  >     }
  >     return result
  > }
  > EOF
  $ ../../src/main.exe run app/main.va; echo exit=$?
  exit=42

A re-exported module is reached through the chain, and an import
cycle is still a cycle when the closing import is unused:

  $ printf 'pub fn answer(): i32 { return 42 }\n' > helper.va
  $ printf 'pub const helper = @import("helper.va")\n' > reexport.va
  $ cat > chainmain.va <<'EOF2'
  > const re = @import("reexport.va")
  > fn main(): i32 { return re.helper.answer() }
  > EOF2
  $ ../../src/main.exe run chainmain.va; echo exit=$?
  exit=42
  $ printf 'const b = @import("./cyb")\npub fn f(): i32 { return b.g() }\n' > cya.va
  $ printf 'const a = @import("./cya")\npub fn g(): i32 { return 42 }\n' > cyb.va
  $ cat > cymain.va <<'EOF2'
  > const a = @import("./cya")
  > fn main(): i32 { return a.f() }
  > EOF2
  $ ../../src/main.exe run cymain.va 2>&1 | head -1
  error[E0203]: these files import each other in a circle involving $TESTCASE_ROOT/cya.va. Break the circle by moving the shared code into a third file
