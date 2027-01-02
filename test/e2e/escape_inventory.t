Frame escape inventory: heap containers, allocation helpers, and
summary propagation. A frame slice stored into a heap container
taints the container, so returning it is rejected; using the
container inside the frame stays legal.

Heap list element:

  $ cat > heap_list_elem.va <<'VAEOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn bad(): collections.List([]i32) | error {
  >     var buf: [4]i32 = [40,2,3,4]
  >     var xs = collections.List([]i32).init(mem.heap.page())
  >     errdefer unsafe { xs.deinit() }
  >     xs.push(buf[0..2])?
  >     return xs }
  > fn main(): i32 { const r = bad()
  >     if !@is_error(r) { var v = r
  >         unsafe { v.deinit() } }
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check heap_list_elem.va 2>&1 | grep -o E0510 | head -1; true
  E0510

Heap list append:

  $ cat > list_append.va <<'VAEOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn bad(): collections.List([]i32) | error {
  >     var buf: [4]i32 = [40,2,3,4]
  >     var inner: [1][]i32 = [buf[0..2]]
  >     var xs = collections.List([]i32).init(mem.heap.page())
  >     errdefer unsafe { xs.deinit() }
  >     xs.append(inner[0..1])?
  >     return xs }
  > fn main(): i32 { const r = bad()
  >     if !@is_error(r) { var v = r
  >         unsafe { v.deinit() } }
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check list_append.va 2>&1 | grep -o E0510 | head -1; true
  E0510

Heap list set:

  $ cat > list_set.va <<'VAEOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn bad(): collections.List([]i32) | error {
  >     var buf: [4]i32 = [40,2,3,4]
  >     var xs = collections.List([]i32).init(mem.heap.page())
  >     errdefer unsafe { xs.deinit() }
  >     xs.push(buf[0..0])?
  >     _ = xs.set(0, buf[0..2])
  >     return xs }
  > fn main(): i32 { const r = bad()
  >     if !@is_error(r) { var v = r
  >         unsafe { v.deinit() } }
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check list_set.va 2>&1 | grep -o E0510 | head -1; true
  E0510

Heap map value:

  $ cat > heap_map_value.va <<'VAEOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn bad(): collections.Map(i64, []i32) | error {
  >     var buf: [4]i32 = [40,2,3,4]
  >     var m = collections.Map(i64, []i32).int_init(mem.heap.page())
  >     errdefer unsafe { m.deinit() }
  >     m.put(1, buf[0..2])?
  >     return m }
  > fn main(): i32 { const r = bad()
  >     if !@is_error(r) { var v = r
  >         unsafe { v.deinit() } }
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check heap_map_value.va 2>&1 | grep -o E0510 | head -1; true
  E0510

Heap struct field through create_init:

  $ cat > heap_struct_field.va <<'VAEOF'
  > const mem = @import("mem")
  > struct Box { xs: []i32 }
  > fn bad(): *Box | error { var buf: [4]i32 = [40,2,3,4]
  >     const p = mem.create_init(Box, mem.heap.page(), Box { xs: buf[0..2] })?
  >     return p }
  > fn main(): i32 { const r = bad()
  >     if @is_error(r) { return 0 }
  >     return r.xs[0] }
  > VAEOF
  $ ../../src/main.exe check heap_struct_field.va 2>&1 | grep -o E0510 | head -1; true
  E0510

alloc_slice_init with a frame value:

  $ cat > alloc_slice_init_frame.va <<'VAEOF'
  > const mem = @import("mem")
  > fn bad(): [][]i32 | error { var buf: [4]i32 = [40,2,3,4]
  >     const xs = mem.alloc_slice_init([]i32, mem.heap.page(), 2, buf[0..2])?
  >     return xs }
  > fn main(): i32 { _ = bad()
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check alloc_slice_init_frame.va 2>&1 | grep -o E0510 | head -1; true
  E0510

dupe of slices:

  $ cat > dupe_nested.va <<'VAEOF'
  > const mem = @import("mem")
  > fn bad(): [][]i32 | error { var buf: [4]i32 = [40,2,3,4]
  >     var inner: [1][]i32 = [buf[0..2]]
  >     const xs = mem.dupe([]i32, mem.heap.page(), inner[0..1])?
  >     return xs }
  > fn main(): i32 { _ = bad()
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check dupe_nested.va 2>&1 | grep -o E0510 | head -1; true
  E0510

mem.copy into a heap slice:

  $ cat > mem_copy_heap.va <<'VAEOF'
  > const mem = @import("mem")
  > fn bad(): [][]i32 | error { var buf: [4]i32 = [40,2,3,4]
  >     var inner: [1][]i32 = [buf[0..2]]
  >     var xs = mem.alloc_slice([]i32, mem.heap.page(), 1)?
  >     mem.copy([]i32, xs, inner[0..1])
  >     return xs }
  > fn main(): i32 { _ = bad()
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check mem_copy_heap.va 2>&1 | grep -o E0510 | head -1; true
  E0510

Slice allocated from a frame fixed allocator:

  $ cat > fixed_alloc_slice.va <<'VAEOF'
  > const mem = @import("mem")
  > fn bad(): []i32 | error { var storage: [4096]u8
  >     var fixed = mem.heap.fixed(storage[0..4096])
  >     defer unsafe { fixed.deinit() }
  >     const xs = mem.alloc_slice(i32, fixed.allocator(), 2)?
  >     return xs }
  > fn main(): i32 { _ = bad()
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check fixed_alloc_slice.va 2>&1 | grep -o E0510 | head -1; true
  E0510

Helper that boxes into the heap:

  $ cat > helper_heap_box.va <<'VAEOF'
  > const mem = @import("mem")
  > struct Box { xs: []i32 }
  > fn box_it(xs: []i32): *Box | error {
  >     const p = mem.create(Box, mem.heap.page())?
  >     p.xs = xs
  >     return p }
  > fn bad(): *Box | error { var buf: [4]i32 = [40,2,3,4]
  >     return box_it(buf[0..2]) }
  > fn main(): i32 { _ = bad()
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check helper_heap_box.va 2>&1 | grep -o E0510 | head -1; true
  E0510

Helper that pushes into a list:

  $ cat > helper_list_push.va <<'VAEOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn wrap(xs: []i32): collections.List([]i32) | error {
  >     var list = collections.List([]i32).init(mem.heap.page())
  >     errdefer unsafe { list.deinit() }
  >     list.push(xs)?
  >     return list }
  > fn bad(): collections.List([]i32) | error { var buf: [4]i32 = [40,2,3,4]
  >     return wrap(buf[0..2]) }
  > fn main(): i32 { const r = bad()
  >     if !@is_error(r) { var v = r
  >         unsafe { v.deinit() } }
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check helper_list_push.va 2>&1 | grep -o E0510 | head -1; true
  E0510

Channel send of a frame slice:

  $ cat > channel_send.va <<'VAEOF'
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > fn bad(): void | error { var buf: [4]i32 = [40,2,3,4]
  >     const pair = sync.Channel([]i32).init_page(2)?
  >     const tx = pair.0
  >     const rx = pair.1
  >     defer rx.deinit()
  >     _ = tx.send(backdrop.root(), buf[0..2])
  >     tx.close()
  >     return }
  > fn main(): i32 { _ = bad()
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check channel_send.va 2>&1 | grep -o E0515 | head -1; true
  E0515

Local container use is legal:

  $ cat > list_local_use.va <<'VAEOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn good(): i32 | error {
  >     var buf: [4]i32 = [40,2,3,4]
  >     var xs = collections.List([]i32).init(mem.heap.page())
  >     defer unsafe { xs.deinit() }
  >     xs.push(buf[0..2])?
  >     return xs.view()[0][0] }
  > fn main(): i32 { _ = good()
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check list_local_use.va 2>/dev/null; echo exit=$?
  exit=0

Local map use is legal:

  $ cat > map_local_use.va <<'VAEOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn good(): i32 | error {
  >     var buf: [4]i32 = [40,2,3,4]
  >     var m = collections.Map(i64, []i32).int_init(mem.heap.page())
  >     defer unsafe { m.deinit() }
  >     m.put(1, buf[0..2])?
  >     const got = m.get(1)
  >     if got == null { return 0 }
  >     return got.?[0] }
  > fn main(): i32 { _ = good()
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check map_local_use.va 2>/dev/null; echo exit=$?
  exit=0

dupe of scalars copies:

  $ cat > dupe_scalar_ok.va <<'VAEOF'
  > const mem = @import("mem")
  > fn good(): []i32 | error { var buf: [4]i32 = [40,2,3,4]
  >     const xs = mem.dupe(i32, mem.heap.page(), buf[0..2])?
  >     return xs }
  > fn main(): i32 { _ = good()
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check dupe_scalar_ok.va 2>/dev/null; echo exit=$?
  exit=0

String push_str copies bytes:

  $ cat > string_push_frame2.va <<'VAEOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn good(): collections.String | error { var buf: [4]u8 = [104,105,0,0]
  >     var s = collections.String.init(mem.heap.page())
  >     errdefer unsafe { s.deinit() }
  >     s.push_str(unsafe { mem.str_from_bytes_unchecked(buf[0..2]) })?
  >     return s }
  > fn main(): i32 { const r = good()
  >     if !@is_error(r) { var v = r
  >         unsafe { v.deinit() } }
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check string_push_frame2.va 2>/dev/null; echo exit=$?
  exit=0

Defer pushing into a returned list: the deferred push captures the
list by reference, so returning it is rejected before the escape
check, because the cleanup would run against the returned header:

  $ cat > defer_push_return.va <<'VAEOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn bad(): collections.List([]i32) | error {
  >     var buf: [4]i32 = [40,2,3,4]
  >     var xs = collections.List([]i32).init(mem.heap.page())
  >     defer { _ = xs.push(buf[0..2]) }
  >     return xs }
  > fn main(): i32 { const r = bad()
  >     if !@is_error(r) { var v = r
  >         unsafe { v.deinit() } }
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check defer_push_return.va 2>&1 | grep -o E0502 | head -1; true
  E0502

Alias of a list pushing, original returned:

  $ cat > alias_push.va <<'VAEOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn bad(): collections.List([]i32) | error {
  >     var buf: [4]i32 = [40,2,3,4]
  >     var xs = collections.List([]i32).init(mem.heap.page())
  >     var ys = xs
  >     const r = ys.push(buf[0..2])
  >     if @is_error(r) {
  >         unsafe { ys.deinit() }
  >         return r
  >     }
  >     return ys }
  > fn main(): i32 { const r = bad()
  >     if !@is_error(r) { var v = r
  >         unsafe { v.deinit() } }
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check alias_push.va 2>&1 | grep -o E0510 | head -1; true
  E0510

Callback mutating a captured list through a pointer to it:

  $ cat > callback_push.va <<'VAEOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn call_it(f: fn(): void): void { f() }
  > fn push_it(p: *collections.List([]i32), s: []i32): void { _ = p.push(s) }
  > fn bad(): collections.List([]i32) | error {
  >     var buf: [4]i32 = [40,2,3,4]
  >     var xs = collections.List([]i32).init(mem.heap.page())
  >     const p = &xs
  >     call_it(fn(): void { push_it(p, buf[0..2])
  >         return })
  >     return xs }
  > fn main(): i32 { const r = bad()
  >     if !@is_error(r) { var v = r
  >         unsafe { v.deinit() } }
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check callback_push.va 2>&1 | grep -o E0510 | head -1; true
  E0510

Helper aliasing its list before pushing:

  $ cat > helper_alias_push.va <<'VAEOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn wrap(xs: []i32): collections.List([]i32) | error {
  >     var list = collections.List([]i32).init(mem.heap.page())
  >     var alias = list
  >     const r = alias.push(xs)
  >     if @is_error(r) {
  >         unsafe { alias.deinit() }
  >         return r
  >     }
  >     return alias }
  > fn bad(): collections.List([]i32) | error { var buf: [4]i32 = [40,2,3,4]
  >     return wrap(buf[0..2]) }
  > fn main(): i32 { const r = bad()
  >     if !@is_error(r) { var v = r
  >         unsafe { v.deinit() } }
  >     return 0 }
  > VAEOF
  $ ../../src/main.exe check helper_alias_push.va 2>&1 | grep -o E0510 | head -1; true
  E0510
Detach inside thread.scope does not unregister the child: the
scope joins it before exit, so a const frame capture is sound and
the child's write is visible after the scope.

  $ cat > scope_detach_run.va <<'VAEOF'
  > const thread = @import("thread")
  > var total: i32 = 0
  > fn main(): i32 { const buf: [4]i32 = [40,2,3,4]
  >     thread.scope {
  >         const h = thread.spawn(fn(): void { unsafe { total = buf[0] + buf[1] }
  >             return })
  >         h.detach()
  >     }
  >     return unsafe { total } }
  > VAEOF
  $ timeout 60 ../../src/main.exe run scope_detach_run.va; echo exit=$?
  warning[W0019]: this `return` is the last statement of a function that returns nothing, so it does nothing; remove it
    --> scope_detach_run.va:6:13
    |
  6 |             return })
    |             ^^^^^^
  exit=42
