Mem stage 2: heap allocators (page, growing arena, GPA, debug),
testing.failing, thread sharing, and the runtime-field pruning
regression (xs.len == 0 must not fold as a compile-time scalar).

  $ cat > heapmain.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > const testing = @import("testing")
  > const thread = @import("thread")
  > fn maybe(xs: []i32): ?[]i32 {
  >     if xs.len == 0 { return null }
  >     return xs
  > }
  > fn work(alloc: mem.Allocator, seed: i32): i32 {
  >     var a = alloc
  >     var total: i32 = 0
  >     var i: usize = 0
  >     while i < 200 {
  >         var xs0 = mem.alloc_slice(u8, a, 64)
  >         if @is_error(xs0) { return -1 }
  >         var xs = xs0
  >         xs[0] = u8(seed)
  >         xs[63] = 1
  >         total = total + i32(xs[0]) + i32(xs[63])
  >         unsafe { mem.free_slice(u8, a, xs) }
  >         i = i + 1
  >     }
  >     return total
  > }
  > fn main(): i32 {
  >     var empty: []i32
  >     if maybe(empty) != null { return 1 }
  >     var pages = heap.page()
  >     const ps = heap.page_size()
  >     if ps < 4096 { return 2 }
  >     var over0 = mem.alloc_bytes(pages, 64, ps * 16)
  >     if @is_error(over0) { return 3 }
  >     var over = over0
  >     if !mem.ptr_is_aligned(u8, over, ps * 16) { return 4 }
  >     unsafe { over[0] = 7 }
  >     var moved = unsafe { mem.remap_bytes(pages, over, 64, ps * 4, ps * 16) }
  >     if moved == null { return 5 }
  >     if !mem.ptr_is_aligned(u8, moved.?, ps * 16) { return 19 }
  >     if unsafe { moved.?[0] } != 7 { return 6 }
  >     unsafe { mem.free_bytes(pages, moved.?, ps * 4, ps * 16) }
  >     var ar0 = heap.arena(pages, 64)
  >     if @is_error(ar0) { return 7 }
  >     var ar = ar0
  >     var aview = ar.allocator()
  >     var i: usize = 0
  >     while i < 40 {
  >         var block0 = mem.alloc_slice(u64, aview, 16)
  >         if @is_error(block0) {
  >             unsafe { ar.deinit() }
  >             return 8
  >         }
  >         var block = block0
  >         block[15] = u64(i)
  >         i = i + 1
  >     }
  >     unsafe { ar.reset() }
  >     unsafe { ar.deinit() }
  >     var g = heap.gpa()
  >     var alloc = g.allocator()
  >     var total: i32 = 0
  >     thread.scope {
  >         // The erased mem.Allocator does not cross threads in safe
  >         // code (its thread-safety class is not in the type), so
  >         // sharing this GPA view is asserted with unsafe.
  >         const h1 = unsafe { thread.spawn(fn(): i32 { return work(alloc, 1) }) }
  >         const h2 = unsafe { thread.spawn(fn(): i32 { return work(alloc, 2) }) }
  >         const h3 = unsafe { thread.spawn(fn(): i32 { return work(alloc, 3) }) }
  >         const h4 = unsafe { thread.spawn(fn(): i32 { return work(alloc, 4) }) }
  >         const r1 = h1.join()
  >         const r2 = h2.join()
  >         const r3 = h3.join()
  >         const r4 = h4.join()
  >         const v1 = if @is_error(r1) { -1 } else { r1 }
  >         const v2 = if @is_error(r2) { -1 } else { r2 }
  >         const v3 = if @is_error(r3) { -1 } else { r3 }
  >         const v4 = if @is_error(r4) { -1 } else { r4 }
  >         total = v1 + v2 + v3 + v4
  >     }
  >     if total != 200 * (2 + 3 + 4 + 5) {
  >         _ = unsafe { g.deinit() }
  >         return 10
  >     }
  >     var dbg = heap.debug(alloc)
  >     var dalloc = dbg.allocator()
  >     var xs0 = mem.alloc_slice(i32, dalloc, 4)
  >     if @is_error(xs0) {
  >         _ = unsafe { dbg.deinit() }
  >         _ = unsafe { g.deinit() }
  >         return 11
  >     }
  >     var xs = xs0
  >     xs[0] = 42
  >     unsafe { mem.free_slice(i32, dalloc, xs) }
  >     unsafe { mem.free_slice(i32, dalloc, xs) }
  >     if dbg.violations() != 1 {
  >         _ = unsafe { dbg.deinit() }
  >         _ = unsafe { g.deinit() }
  >         return 12
  >     }
  >     if dbg.last_violation() != heap.DebugViolation.DoubleFree {
  >         _ = unsafe { dbg.deinit() }
  >         _ = unsafe { g.deinit() }
  >         return 13
  >     }
  >     if unsafe { dbg.deinit() } != 0 {
  >         _ = unsafe { g.deinit() }
  >         return 14
  >     }
  >     var failing = testing.failing(alloc, 1)
  >     var falloc = failing.allocator()
  >     var one0 = mem.alloc_slice(u8, falloc, 16)
  >     if @is_error(one0) {
  >         unsafe { failing.deinit() }
  >         _ = unsafe { g.deinit() }
  >         return 15
  >     }
  >     var one = one0
  >     var two = mem.alloc_slice(u8, falloc, 16)
  >     if !@is_error(two) {
  >         unsafe { failing.deinit() }
  >         _ = unsafe { g.deinit() }
  >         return 16
  >     }
  >     unsafe { mem.free_slice(u8, falloc, one) }
  >     unsafe { failing.deinit() }
  >     var stats = g.stats()
  >     if stats.live_allocations != 0 {
  >         _ = unsafe { g.deinit() }
  >         return 17
  >     }
  >     if unsafe { g.deinit() } != 0 { return 18 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run --mode debug heapmain.va 2>/dev/null; echo exit=$?
  exit=42
  $ ../../src/main.exe run --mode release-safe heapmain.va 2>/dev/null; echo exit=$?
  exit=42
  $ ../../src/main.exe run --mode release-fast heapmain.va 2>/dev/null; echo exit=$?
  exit=42
  $ ../../src/main.exe run --mode release-small heapmain.va 2>/dev/null; echo exit=$?
  exit=42

Over-aligned page remap keeps its alignment in every process.
The kernel only page-aligns a moved mapping, so growing an
over-aligned block through mremap lost the alignment whenever
the mapping could not grow in place (about one run in six).
Loop fresh processes so address placement varies:

  $ cat > overalign.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var pages = heap.page()
  >     const ps = heap.page_size()
  >     var over0 = mem.alloc_bytes(pages, 64, ps * 16)
  >     if @is_error(over0) { return 3 }
  >     var over = over0
  >     if !mem.ptr_is_aligned(u8, over, ps * 16) { return 4 }
  >     unsafe { over[0] = 7 }
  >     var moved = unsafe { mem.remap_bytes(pages, over, 64, ps * 4, ps * 16) }
  >     if moved == null { return 5 }
  >     if !mem.ptr_is_aligned(u8, moved.?, ps * 16) { return 6 }
  >     if unsafe { moved.?[0] } != 7 { return 7 }
  >     unsafe { mem.free_bytes(pages, moved.?, ps * 4, ps * 16) }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe build -o overalign overalign.va 2>/dev/null; echo build=$?
  build=0
  $ fails=0; for i in $(seq 1 100); do ./overalign; rc=$?; if [ $rc -ne 42 ]; then fails=$((fails + 1)); fi; done; echo fails=$fails
  fails=0

Freestanding builds reject the hosted page and GPA allocators:
  $ cat > freestanding_heap.va <<'EOF'
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var pages = heap.page()
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check --freestanding freestanding_heap.va 2>&1 | grep -c "needs a hosted runtime"; ../../src/main.exe check --freestanding freestanding_heap.va 2>/dev/null; echo exit=$?
  1
  exit=1

Owner operations are receiver methods. The old prefixed free-function
spellings are package-internal definitions, rejected from user code with
the method form named:
  $ cat > prefixed.va <<'EOF'
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var arena = heap.arena(heap.page(), 128)
  >     if @is_error(arena) { return 1 }
  >     var owned = arena
  >     heap.arena_reset(&owned)
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check prefixed.va 2>&1 | grep -c "call it on its receiver as .reset()."; ../../src/main.exe check prefixed.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > prefixed_method.va <<'EOF'
  > const heap = @import("heap")
  > const testing = @import("testing")
  > fn main(): i32 {
  >     var owned = heap.arena(heap.page(), 128)
  >     if @is_error(owned) { return 1 }
  >     var arena = owned
  >     unsafe { arena.reset() }
  >     unsafe { arena.deinit() }
  >     var failing = testing.failing(heap.page(), 0)
  >     _ = failing.allocator()
  >     unsafe { failing.deinit() }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run prefixed_method.va 2>/dev/null; echo exit=$?
  exit=42
