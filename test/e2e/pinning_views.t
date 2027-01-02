Pinning proof tests: current allocator view behavior, recorded
before the pinning gate replaces the owner tables. Taking a view
pins an inline owner to its binding; query methods do not pin,
reset does not unpin, deinit clears the pin so a reassigned owner
pins again on its next view, and branch or loop views pin at the
join. Views themselves are copyable values that may be stored,
captured, deferred, and passed through generic helpers while the
owner stays put.

  $ cat > pinned_moves.va <<'EOF'
  > const mem = @import("mem")
  > struct Holder { fx: mem.heap.Fixed }
  > fn branch_view(): i32 {
  >     var buf: [256]u8
  >     var fx = mem.heap.fixed(buf[0..256])
  >     if buf[0] == 0 { _ = fx.allocator() }
  >     var moved = fx
  >     unsafe { moved.deinit() }
  >     return 1
  > }
  > fn loop_view(): i32 {
  >     var buf: [256]u8
  >     var fx = mem.heap.fixed(buf[0..256])
  >     var i: i32 = 0
  >     while i < 2 { _ = fx.allocator()
  >         i = i + 1 }
  >     var moved = fx
  >     unsafe { moved.deinit() }
  >     return 2
  > }
  > fn reset_keeps_pin(): i32 {
  >     var buf: [256]u8
  >     var fx = mem.heap.fixed(buf[0..256])
  >     _ = fx.allocator()
  >     unsafe { fx.reset() }
  >     var moved = fx
  >     unsafe { moved.deinit() }
  >     return 3
  > }
  > fn repin_after_deinit(): i32 {
  >     var buf: [256]u8
  >     var fx = mem.heap.fixed(buf[0..256])
  >     _ = fx.allocator()
  >     unsafe { fx.deinit() }
  >     fx = mem.heap.fixed(buf[0..128])
  >     _ = fx.allocator()
  >     var moved = fx
  >     unsafe { moved.deinit() }
  >     return 4
  > }
  > fn field_extract(): i32 {
  >     var buf: [256]u8
  >     var holder = Holder { fx: mem.heap.fixed(buf[0..256]) }
  >     _ = holder.fx.allocator()
  >     var moved = holder.fx
  >     unsafe { moved.deinit() }
  >     return 5
  > }
  > fn optional_extract(): i32 {
  >     var buf: [256]u8
  >     var maybe: ?mem.heap.Fixed = mem.heap.fixed(buf[0..256])
  >     if maybe == null { return 6 }
  >     var fx = maybe.?
  >     _ = fx.allocator()
  >     var moved = fx
  >     unsafe { moved.deinit() }
  >     return 7
  > }
  > fn multiple_views(): i32 {
  >     var buf: [256]u8
  >     var fx = mem.heap.fixed(buf[0..256])
  >     const a = fx.allocator()
  >     const b = fx.allocator()
  >     _ = a
  >     _ = b
  >     var moved = fx
  >     unsafe { moved.deinit() }
  >     return 8
  > }
  > fn main(): i32 { return branch_view() }
  > EOF
  $ ../../src/main.exe check pinned_moves.va 2>&1 | grep -ac 'error\[E0519\]'
  7

Query methods borrow without pinning, and a view may be stored,
captured by a closure, used in a defer, and passed through a
generic helper while the owner stays in its binding:

  $ cat > view_uses.va <<'EOF'
  > const mem = @import("mem")
  > struct Holder { view: mem.Allocator }
  > fn use_view(T: type, view: mem.Allocator, value: T): T { _ = view
  >     return value }
  > fn main(): i32 {
  >     var buf: [256]u8
  >     var fx = mem.heap.fixed(buf[0..256])
  >     _ = fx.used()
  >     var moved = fx
  >     var holder = Holder { view: moved.allocator() }
  >     const f = fn(): i32 { var xs0 = mem.alloc_slice(u8, holder.view, 8)
  >         if @is_error(xs0) { return 1 }
  >         return 40 }
  >     defer { _ = holder.view }
  >     const n = use_view(i32, holder.view, f())
  >     unsafe { moved.deinit() }
  >     return n + 2
  > }
  > EOF
  $ ../../src/main.exe run view_uses.va 2>/dev/null; echo exit=$?
  exit=42
