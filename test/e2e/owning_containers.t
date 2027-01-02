Owning containers are must-consume: List(T), Map(K, V), and String
declare #[must_consume(using = [deinit])], and Bytes inherits it as
an alias for List(u8). Copying moves, forgetting is E0501 naming
deinit, finishing twice is E0502, and a nested owning container is
E0517 for now. A by-value parameter takes ownership (bind a mutable
local to finish it); read-only helpers take *List(T) or a slice
view. Arena-backed containers deinit before the arena reset.
Fixed containers stay copyable with no obligation.

  $ cat > owning.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn finish_it(xs: collections.List(i32)): i32 {
  >     var local = xs
  >     const n = local.len()
  >     unsafe { local.deinit() }
  >     return i32(n)
  > }
  > fn sum_ptr(xs: *collections.List(i32)): i32 {
  >     var total: i32 = 0
  >     var i: usize = 0
  >     while i < xs.len() {
  >         total = total + xs.get(i).?
  >         i = i + 1
  >     }
  >     return total
  > }
  > fn sum_view(xs: []const i32): i32 {
  >     var total: i32 = 0
  >     var i: usize = 0
  >     while i < xs.len {
  >         total = total + xs[i]
  >         i = i + 1
  >     }
  >     return total
  > }
  > fn main(): void | error {
  >     var state = mem.heap.gpa()
  >     defer {
  >         const leaks = unsafe { state.deinit() }
  >         _ = fmt.println("leaks {}", [leaks])
  >     }
  >     const alloc = state.allocator()
  >     var xs = collections.List(i32).init(alloc)
  >     defer unsafe { xs.deinit() }
  >     xs.append([40, 2])?
  >     fmt.println("ptr {} view {}", [sum_ptr(&xs), sum_view(xs.view())])?
  >     var zs = collections.List(i32).init(alloc)
  >     _ = zs.append([40, 2])
  >     fmt.println("transferred len {}", [finish_it(zs)])?
  >     var arena = mem.heap.arena(alloc, 256)?
  >     defer unsafe { arena.deinit() }
  >     var ys = collections.List(i32).init(arena.allocator())
  >     _ = ys.append([1, 2, 3])
  >     const arena_len = ys.len()
  >     unsafe { ys.deinit() }
  >     unsafe { arena.reset() }
  >     fmt.println("arena len {}", [arena_len])?
  >     var s = collections.String.init(alloc)
  >     defer unsafe { s.deinit() }
  >     s.push_str("owned")?
  >     var m: collections.Map(str, i32) = collections.Map(str, i32).str_init(alloc)
  >     defer unsafe { m.deinit() }
  >     m.put("answer", 42)?
  >     var bytes = collections.Bytes.init(alloc)
  >     defer unsafe { bytes.deinit() }
  >     bytes.push(u8(65))?
  >     fmt.println("string {} map {} bytes {}", [s.as_str(), m.get("answer").?, bytes.get(0).?])?
  >     var buf: [2]i32
  >     var fl: collections.FixedList(i32) = collections.FixedList(i32).on_buf(buf[0..2])
  >     fl.append([40, 2])?
  >     var copy = fl
  >     fmt.println("fixed {} {}", [fl.get(0).?, copy.get(1).?])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run owning.va 2>/dev/null; echo exit=$?
  ptr 42 view 42
  transferred len 2
  arena len 3
  string owned map 42 bytes 65
  fixed 40 2
  leaks 0
  exit=0

Copying an owning container moves it, so finishing both bindings
is a double finish:

  $ cat > double.va <<'EOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn main(): void | error {
  >     var xs = collections.List(i32).init(mem.heap.page())
  >     _ = xs.push(1)
  >     var ys = xs
  >     unsafe { xs.deinit() }
  >     unsafe { ys.deinit() }
  >     return
  > }
  > EOF
  $ ../../src/main.exe check double.va 2>&1 | grep -ao 'error\[E0502\]' | head -1; true
  error[E0502]

Forgetting an owning container names the finisher:

  $ cat > forgotten.va <<'EOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn main(): void | error {
  >     var xs = collections.List(i32).init(mem.heap.page())
  >     xs.push(1)?
  >     return
  > }
  > EOF
  $ ../../src/main.exe check forgotten.va 2>&1 | grep -a 'error\[E0501\]' | head -1; true
  error[E0501]: `xs` is never finished on the exit path. Finish this List(i32) exactly once using one of: `deinit(self: *List(T)): void`, or transfer it to the caller by returning it

A nested owning container is a must-consume element, rejected
with E0517 until containers finish their elements recursively:

  $ cat > nested.va <<'EOF'
  > const collections = @import("collections")
  > pub fn a(xs: collections.List(collections.List(i32))): void { }
  > pub fn b(xs: collections.List(collections.String)): void { }
  > pub fn c(m: collections.Map(i64, collections.List(i32))): void { }
  > EOF
  $ ../../src/main.exe check nested.va 2>&1 | grep -ac 'error\[E0517\]'
  3
  $ ../../src/main.exe check nested.va 2>&1 | grep -ao '`collections.List(collections.List(i32))` is not supported yet' | head -1; true
  `collections.List(collections.List(i32))` is not supported yet

A Bytes field borrows in place, a Bytes parameter transfers, and
an errdeferred container can be returned inside an optional:

  $ cat > bytes_field.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const collections = @import("collections")
  > #[must_consume(using = [deinit])]
  > struct Holder { pub names: collections.Bytes }
  > fn Holder.deinit(self: *Holder): void {
  >     unsafe { self.names.deinit() }
  > }
  > fn take(owned: collections.Bytes): usize {
  >     var data: collections.Bytes = owned
  >     defer unsafe { data.deinit() }
  >     return data.view().len
  > }
  > fn maybe(): ?collections.Bytes | error {
  >     var data = collections.Bytes.init(mem.heap.page())
  >     errdefer unsafe { data.deinit() }
  >     data.push(u8(65))?
  >     return data
  > }
  > fn main(): void | error {
  >     var h = Holder { names: collections.Bytes.init(mem.heap.page()) }
  >     defer unsafe { h.deinit() }
  >     h.names.push(u8(66))?
  >     fmt.println("field {} {}", [h.names.len(), h.names.get(0).?])?
  >     var b = collections.Bytes.init(mem.heap.page())
  >     _ = b.append([1, 2, 3])
  >     fmt.println("taken {}", [take(b)])?
  >     const m = maybe()?
  >     if m != null {
  >         var c = m.?
  >         defer unsafe { c.deinit() }
  >         fmt.println("maybe {}", [c.get(0).?])?
  >     }
  > }
  > EOF
  $ ../../src/main.exe run bytes_field.va 2>/dev/null; echo exit=$?
  field 1 66
  taken 3
  maybe 65
  exit=0
