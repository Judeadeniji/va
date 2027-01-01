Allocator owners are move-only must-consume values. `mem.heap.Gpa`,
`mem.heap.Fixed`, `mem.heap.Arena`, `mem.heap.DebugAllocator`, and
`testing.FailingAllocator` transfer their deinit obligation on
assignment, by-value pass, return, and struct store; the erased
`mem.Allocator` view is the copyable part. Taking a view pins an
inline owner to its binding, `deinit()` consumes, reset borrows,
zero owners are defined, and deferred or errdeferred finishes
capture the owner by reference.

Move before taking a view, borrow through a view and through an
owner pointer, transfer through a helper, extract from a wrapper
and an optional, and finish every owner exactly once:

  $ cat > move_borrow.va <<'EOF'
  > const mem = @import("mem")
  > struct Holder { arena: mem.heap.Arena, n: i32 }
  > fn allocate(view: mem.Allocator): i32 {
  >     var xs0 = mem.alloc_slice(u8, view, 4)
  >     if @is_error(xs0) { return 1 }
  >     var xs = xs0
  >     xs[0] = 40
  >     return i32(xs[0])
  > }
  > fn arena_reserved(arena: *mem.heap.Arena): usize { return arena.reserved() }
  > fn finish(arena: mem.heap.Arena): i32 {
  >     var owned = arena
  >     unsafe { owned.deinit() }
  >     return 2
  > }
  > fn main(): i32 {
  >     var made = mem.heap.arena(mem.heap.page(), 128)
  >     if @is_error(made) { return 1 }
  >     var holder = Holder { arena: made, n: 7 }
  >     var arena = holder.arena
  >     if arena_reserved(&arena) == 0 {
  >         unsafe { arena.deinit() }
  >         return 2
  >     }
  >     const view = arena.allocator()
  >     const allocated = allocate(view)
  >     unsafe { arena.deinit() }
  >     var maybe: ?mem.heap.Arena
  >     var made2 = mem.heap.arena(mem.heap.page(), 128)
  >     if @is_error(made2) { return 3 }
  >     maybe = made2
  >     if maybe == null { return 4 }
  >     var second = maybe.?
  >     return allocated + finish(second)
  > }
  > EOF
  $ ../../src/main.exe run move_borrow.va 2>/dev/null; echo exit=$?
  exit=42
  $ ../../src/main.exe run --mode release-fast move_borrow.va 2>/dev/null; echo exit=$?
  exit=42

Defer and errdefer finish the owner's current state, including
allocations made through views after scheduling:

  $ cat > defer_errdefer.va <<'EOF'
  > const mem = @import("mem")
  > fn make(fail: bool): mem.heap.Arena | mem.AllocError {
  >     var made = mem.heap.arena(mem.heap.page(), 128)
  >     if @is_error(made) { return mem.AllocError.OutOfMemory }
  >     var arena = made
  >     errdefer unsafe { arena.deinit() }
  >     if fail { return mem.AllocError.OutOfMemory }
  >     return arena
  > }
  > fn main(): i32 {
  >     var failed = make(true)
  >     if !@is_error(failed) {
  >         var unexpected = failed
  >         unsafe { unexpected.deinit() }
  >         return 1
  >     }
  >     var made = make(false)
  >     if @is_error(made) { return 2 }
  >     var arena = made
  >     defer unsafe { arena.deinit() }
  >     const view = arena.allocator()
  >     var xs0 = mem.alloc_slice(u8, view, 8)
  >     if @is_error(xs0) { return 3 }
  >     var xs = xs0
  >     xs[0] = 42
  >     return i32(xs[0])
  > }
  > EOF
  $ ../../src/main.exe run defer_errdefer.va 2>/dev/null; echo exit=$?
  exit=42

Zero owners carry no obligation and report out of memory, except
zero Gpa, which panics naming `mem.heap.gpa()`:

  $ cat > zero_owners.va <<'EOF'
  > const mem = @import("mem")
  > const testing = @import("testing")
  > fn main(): i32 {
  >     var fx: mem.heap.Fixed
  >     if !@is_error(mem.alloc_bytes(fx.allocator(), 16, 1)) { return 1 }
  >     unsafe { fx.deinit() }
  >     var ar: mem.heap.Arena
  >     if !@is_error(mem.alloc_bytes(ar.allocator(), 16, 1)) { return 2 }
  >     var made = mem.heap.arena(mem.heap.page(), 128)
  >     if @is_error(made) { return 3 }
  >     ar = made
  >     unsafe { ar.deinit() }
  >     var dbg: mem.heap.DebugAllocator
  >     if !@is_error(mem.alloc_bytes(dbg.allocator(), 16, 1)) { return 4 }
  >     if unsafe { dbg.deinit() } != 0 { return 5 }
  >     var failing: testing.FailingAllocator
  >     if !@is_error(mem.alloc_bytes(failing.allocator(), 16, 1)) { return 6 }
  >     unsafe { failing.deinit() }
  >     var maybe: ?mem.heap.Arena
  >     _ = maybe
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run zero_owners.va 2>/dev/null; echo exit=$?
  exit=42
  $ cat > zero_gpa.va <<'EOF'
  > const mem = @import("mem")
  > fn main(): i32 {
  >     var g: mem.heap.Gpa
  >     _ = g.stats()
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run zero_gpa.va 2>&1 | grep -c "create one with mem.heap.gpa()"; ../../src/main.exe run zero_gpa.va 2>/dev/null; echo exit=$?
  1
  exit=101

Copy use, forgotten owner, overwrite, double deinit, safe deinit,
and explicit finish after a deferred finish are rejected:

  $ cat > rejected.va <<'EOF'
  > const mem = @import("mem")
  > fn copy_use(): i32 {
  >     var g = mem.heap.gpa()
  >     var moved = g
  >     _ = g.stats()
  >     unsafe { moved.deinit() }
  >     return 1
  > }
  > fn forgotten(): i32 {
  >     var made = mem.heap.arena(mem.heap.page(), 128)
  >     if @is_error(made) { return 1 }
  >     var arena = made
  >     return 2
  > }
  > fn overwrite(): i32 {
  >     var g = mem.heap.gpa()
  >     g = mem.heap.gpa()
  >     unsafe { g.deinit() }
  >     return 3
  > }
  > fn double_deinit(): i32 {
  >     var made = mem.heap.arena(mem.heap.page(), 128)
  >     if @is_error(made) { return 1 }
  >     var arena = made
  >     unsafe { arena.deinit() }
  >     unsafe { arena.deinit() }
  >     return 4
  > }
  > fn defer_then_finish(): i32 {
  >     var made = mem.heap.arena(mem.heap.page(), 128)
  >     if @is_error(made) { return 1 }
  >     var arena = made
  >     defer unsafe { arena.deinit() }
  >     unsafe { arena.deinit() }
  >     return 6
  > }
  > fn main(): i32 { return copy_use() }
  > EOF
  $ ../../src/main.exe check rejected.va 2>&1 | grep -ac 'error\[E0502\]'
  3
  $ ../../src/main.exe check rejected.va 2>&1 | grep -ac 'error\[E0501\]'
  2
  $ cat > safe_deinit.va <<'EOF'
  > const mem = @import("mem")
  > fn main(): i32 {
  >     var made = mem.heap.arena(mem.heap.page(), 128)
  >     if @is_error(made) { return 1 }
  >     var arena = made
  >     arena.deinit()
  >     return 5
  > }
  > EOF
  $ ../../src/main.exe check safe_deinit.va 2>&1 | grep -ac 'error\[E0400\]'
  1

Moving an inline owner after taking a view is E0519, in store,
return, and struct positions. A Gpa may move after a view:

  $ cat > pinned.va <<'EOF'
  > const mem = @import("mem")
  > struct Holder { dbg: mem.heap.DebugAllocator }
  > fn store_move(): i32 {
  >     var buf: [256]u8
  >     var fx = mem.heap.fixed(buf[0..256])
  >     _ = fx.allocator()
  >     var moved = fx
  >     unsafe { moved.deinit() }
  >     return 1
  > }
  > fn return_move(): mem.heap.Arena | i32 {
  >     var made = mem.heap.arena(mem.heap.page(), 128)
  >     if @is_error(made) { return 1 }
  >     var arena = made
  >     _ = arena.allocator()
  >     return arena
  > }
  > fn struct_move(): i32 {
  >     var dbg = mem.heap.debug(mem.heap.page())
  >     _ = dbg.allocator()
  >     var holder = Holder { dbg: dbg }
  >     unsafe { holder.dbg.deinit() }
  >     return 2
  > }
  > fn main(): i32 { return store_move() }
  > EOF
  $ ../../src/main.exe check pinned.va 2>&1 | grep -ac 'error\[E0519\]'
  3
  $ cat > gpa_move_view.va <<'EOF'
  > const mem = @import("mem")
  > fn main(): i32 {
  >     var g = mem.heap.gpa()
  >     const view = g.allocator()
  >     var moved = g
  >     var xs0 = mem.alloc_slice(u8, view, 8)
  >     if @is_error(xs0) {
  >         unsafe { moved.deinit() }
  >         return 1
  >     }
  >     var xs = xs0
  >     xs[0] = 42
  >     const result = i32(xs[0])
  >     unsafe { mem.free_slice(u8, view, xs) }
  >     if unsafe { moved.deinit() } != 0 { return 2 }
  >     return result
  > }
  > EOF
  $ ../../src/main.exe run gpa_move_view.va 2>/dev/null; echo exit=$?
  exit=42

Owners are not container elements or sync payloads:

  $ cat > containers.va <<'EOF'
  > const collections = @import("collections")
  > const mem = @import("mem")
  > const sync = @import("sync")
  > const testing = @import("testing")
  > pub fn a(xs: collections.List(mem.heap.Arena)): void { }
  > pub fn b(m: collections.Map(i64, mem.heap.Gpa)): void { }
  > pub fn c(m: sync.Mutex(mem.heap.Fixed)): void { }
  > pub fn d(xs: collections.List(testing.FailingAllocator)): void { }
  > pub fn e(xs: collections.List(mem.heap.DebugAllocator)): void { }
  > pub fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check containers.va 2>&1 | grep -ac 'error\[E0517\]'
  5

A Gpa moves into a child once and is deinited there; sharing goes
through thread-safe views. Single-threaded owners and erased
views do not cross:

  $ cat > threads.va <<'EOF'
  > const mem = @import("mem")
  > const thread = @import("thread")
  > fn main(): i32 {
  >     var g = mem.heap.gpa()
  >     const shared = g.thread_safe_allocator()
  >     var total: i32 = 0
  >     thread.scope {
  >         const h = thread.spawn(fn(): i32 {
  >             const view = shared.allocator()
  >             var xs0 = mem.alloc_slice(u8, view, 8)
  >             if @is_error(xs0) { return 1 }
  >             var xs = xs0
  >             xs[0] = 40
  >             const result = i32(xs[0])
  >             unsafe { mem.free_slice(u8, view, xs) }
  >             return result
  >         })
  >         const r = h.join()
  >         total = if @is_error(r) { 1 } else { r }
  >     }
  >     if unsafe { g.deinit() } != 0 { return 2 }
  >     var moved = mem.heap.gpa()
  >     const h2 = thread.spawn(child, [moved])
  >     const r2 = h2.join()
  >     if @is_error(r2) { return 3 }
  >     return total + r2
  > }
  > fn child(owned_in: mem.heap.Gpa): i32 {
  >         var owned = owned_in
  >         const view = owned.allocator()
  >         var xs0 = mem.alloc_slice(u8, view, 8)
  >         if @is_error(xs0) {
  >             unsafe { owned.deinit() }
  >             return 1
  >         }
  >         var xs = xs0
  >         xs[0] = 2
  >         const result = i32(xs[0])
  >         unsafe { mem.free_slice(u8, view, xs) }
  >         if unsafe { owned.deinit() } != 0 { return 3 }
  >         return result
  > }
  > EOF
  $ ../../src/main.exe run threads.va 2>/dev/null; echo exit=$?
  exit=42
  $ cat > cross_rejected.va <<'EOF'
  > const mem = @import("mem")
  > const thread = @import("thread")
  > fn main(): i32 {
  >     var made = mem.heap.arena(mem.heap.page(), 128)
  >     if @is_error(made) { return 1 }
  >     var arena = made
  >     const view = arena.allocator()
  >     thread.scope {
  >         const h = thread.spawn(fn(): i32 {
  >             _ = view
  >             return 1
  >         })
  >         _ = h.join()
  >     }
  >     unsafe { arena.deinit() }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check cross_rejected.va 2>&1 | grep -ac 'error\[E0514\]'
  1

Caller-alias constructors: the buffer stays the caller's, writing
through the alias writes into the container, and `String.on_buf`
requires unsafe because the alias could break UTF-8:

  $ cat > alias.va <<'EOF'
  > const collections = @import("collections")
  > fn main(): i32 {
  >     var buf: [4]i32
  >     var xs: collections.List(i32) = collections.List(i32).on_buf(buf[0..4])
  >     if @is_error(xs.push(40)) { return 1 }
  >     buf[0] = 42
  >     if xs.get(0).? != 42 { return 2 }
  >     unsafe { xs.deinit() }
  >     buf[0] = 7
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run alias.va 2>/dev/null; echo exit=$?
  exit=42
  $ cat > string_alias.va <<'EOF'
  > const collections = @import("collections")
  > fn main(): i32 {
  >     var buf: [8]u8
  >     var s = collections.String.on_buf(buf[0..8])
  >     _ = s
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check string_alias.va 2>&1 | grep -ac 'error\[E0400\]'
  1

A panic inside a callee returning a large aggregate propagates to
the caller instead of continuing on a zero result:

  $ cat > panic_aggregate.va <<'EOF'
  > struct Big { a: i64, b: i64, c: i64, d: i64 }
  > fn boom(): Big { panic("boom") }
  > fn main(): i32 {
  >     const big = boom()
  >     return i32(big.a)
  > }
  > EOF
  $ ../../src/main.exe run panic_aggregate.va 2>/dev/null; echo exit=$?
  exit=101
