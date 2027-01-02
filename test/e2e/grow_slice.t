mem.grow_slice in isolation, with no deferred free of the old slice:
large GPA growth and shrink, empty slices, 64-aligned elements,
overflow and fixed-buffer failure leaving the original valid, and
growth through the page, debug, fixed, and arena allocators.
  $ cat > grow_slice.va <<'EOF'
  > const mem = @import("mem")
  > 
  > fn gpa_case(): i32 {
  >     var g = mem.heap.gpa()
  >     defer unsafe { _ = g.deinit() }
  >     const alloc = g.allocator()
  >     // Large GPA grow, shrink, and same-size grow, no defer involved.
  >     const xs0 = mem.alloc_slice(f64, alloc, 100000)
  >     if @is_error(xs0) { return 1 }
  >     var xs = xs0
  >     var i: usize = 0
  >     while i < 100000 {
  >         xs[i] = f64(i) + 0.5
  >         i += 1
  >     }
  >     const grown0 = unsafe { mem.grow_slice(f64, alloc, xs, 200000) }
  >     if @is_error(grown0) { return 2 }
  >     var grown = grown0
  >     if grown.len != 200000 { return 3 }
  >     i = 0
  >     while i < 100000 {
  >         if grown[i] != f64(i) + 0.5 { return 4 }
  >         i += 1
  >     }
  >     if grown[100000] != 0.0 || grown[199999] != 0.0 { return 5 }
  >     const shrunk0 = unsafe { mem.grow_slice(f64, alloc, grown, 50000) }
  >     if @is_error(shrunk0) { return 6 }
  >     var shrunk = shrunk0
  >     if shrunk.len != 50000 || shrunk[49999] != 49999.5 { return 7 }
  >     const same0 = unsafe { mem.grow_slice(f64, alloc, shrunk, 50000) }
  >     if @is_error(same0) { return 8 }
  >     var same = same0
  >     if same.len != 50000 || same[0] != 0.5 { return 9 }
  >     unsafe { mem.free_slice(f64, alloc, same) }
  >     // Empty to non-empty and back to empty.
  >     const empty0 = mem.alloc_slice(i32, alloc, 0)
  >     if @is_error(empty0) { return 10 }
  >     const from_empty0 = unsafe { mem.grow_slice(i32, alloc, empty0, 10) }
  >     if @is_error(from_empty0) { return 11 }
  >     var from_empty = from_empty0
  >     from_empty[9] = 42
  >     const to_empty0 = unsafe { mem.grow_slice(i32, alloc, from_empty, 0) }
  >     if @is_error(to_empty0) { return 12 }
  >     if to_empty0.len != 0 { return 13 }
  >     unsafe { mem.free_slice(i32, alloc, to_empty0) }
  >     // 64-aligned element type stays 64-aligned across growth.
  >     const vecs0 = mem.alloc_slice(vec(f64, 8), alloc, 4)
  >     if @is_error(vecs0) { return 14 }
  >     var vecs = vecs0
  >     vecs[0] = vec(f64, 8) { 1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0 }
  >     const vecs_grown0 = unsafe { mem.grow_slice(vec(f64, 8), alloc, vecs, 64) }
  >     if @is_error(vecs_grown0) { return 15 }
  >     const vecs_grown = vecs_grown0
  >     if vecs_grown.len != 64 { return 16 }
  >     if !mem.ptr_is_aligned(vec(f64, 8), unsafe { mem.ptr_from_slice(vec(f64, 8), vecs_grown) }, 64) { return 17 }
  >     unsafe { mem.free_slice(vec(f64, 8), alloc, vecs_grown) }
  >     // Overflow growth fails as an error and leaves the original valid.
  >     const small0 = mem.alloc_slice(u64, alloc, 4)
  >     if @is_error(small0) { return 18 }
  >     var small = small0
  >     small[0] = 7
  >     const huge = unsafe { mem.grow_slice(u64, alloc, small, usize(18446744073709551615) / 4) }
  >     if !@is_error(huge) { return 19 }
  >     if small[0] != 7 { return 20 }
  >     unsafe { mem.free_slice(u64, alloc, small) }
  >     if g.stats().live_allocations != 0 { return 21 }
  >     return 0
  > }
  > 
  > fn rest_case(): i32 {
  >     // Page allocator.
  >     const page = mem.heap.page()
  >     const page_xs0 = mem.alloc_slice(i32, page, 1000)
  >     if @is_error(page_xs0) { return 22 }
  >     var page_xs = page_xs0
  >     page_xs[999] = 42
  >     const page_grown0 = unsafe { mem.grow_slice(i32, page, page_xs, 5000) }
  >     if @is_error(page_grown0) { return 23 }
  >     if page_grown0.len != 5000 || page_grown0[999] != 42 { return 24 }
  >     unsafe { mem.free_slice(i32, page, page_grown0) }
  >     // Debug allocator over GPA: growth is tracked, no violations or leaks.
  >     var g2 = mem.heap.gpa()
  >     defer unsafe { _ = g2.deinit() }
  >     var dbg = mem.heap.debug(g2.allocator())
  >     defer unsafe { _ = dbg.deinit() }
  >     const dalloc = dbg.allocator()
  >     const dbg_xs0 = mem.alloc_slice(i32, dalloc, 100)
  >     if @is_error(dbg_xs0) { return 25 }
  >     var dbg_xs = dbg_xs0
  >     dbg_xs[99] = 42
  >     const dbg_grown0 = unsafe { mem.grow_slice_init(i32, dalloc, dbg_xs, 10000, 7) }
  >     if @is_error(dbg_grown0) { return 26 }
  >     if dbg_grown0.len != 10000 || dbg_grown0[99] != 42 || dbg_grown0[100] != 7 || dbg_grown0[9999] != 7 { return 27 }
  >     unsafe { mem.free_slice(i32, dalloc, dbg_grown0) }
  >     if dbg.violations() != 0 { return 28 }
  >     // Fixed allocator: non-last block grows by allocate-and-copy, and a
  >     // growth the buffer cannot satisfy fails with the original valid.
  >     var storage: [4096]u8
  >     var fx = mem.heap.fixed(storage[0..4096])
  >     defer unsafe { fx.deinit() }
  >     const falloc = fx.allocator()
  >     const a0 = mem.alloc_slice(i32, falloc, 4)
  >     if @is_error(a0) { return 31 }
  >     var a = a0
  >     a[0] = 11
  >     const b0 = mem.alloc_slice(i32, falloc, 4)
  >     if @is_error(b0) { return 32 }
  >     const a_grown0 = unsafe { mem.grow_slice(i32, falloc, a, 64) }
  >     if @is_error(a_grown0) { return 33 }
  >     if a_grown0.len != 64 || a_grown0[0] != 11 { return 34 }
  >     const a_huge = unsafe { mem.grow_slice(i32, falloc, a_grown0, 100000) }
  >     if !@is_error(a_huge) { return 35 }
  >     if a_grown0[0] != 11 { return 36 }
  >     unsafe { mem.free_slice(i32, falloc, a_grown0) }
  >     unsafe { mem.free_slice(i32, falloc, b0) }
  >     // Arena allocator.
  >     var g3 = mem.heap.gpa()
  >     defer unsafe { _ = g3.deinit() }
  >     const arena0 = mem.heap.arena(g3.allocator(), 1024)
  >     if @is_error(arena0) { return 37 }
  >     var arena = arena0
  >     defer unsafe { arena.deinit() }
  >     const aralloc = arena.allocator()
  >     const ar_xs0 = mem.alloc_slice(i32, aralloc, 10)
  >     if @is_error(ar_xs0) { return 38 }
  >     var ar_xs = ar_xs0
  >     ar_xs[9] = 42
  >     const ar_grown0 = unsafe { mem.grow_slice(i32, aralloc, ar_xs, 10000) }
  >     if @is_error(ar_grown0) { return 39 }
  >     if ar_grown0.len != 10000 || ar_grown0[9] != 42 { return 40 }
  >     return 0
  > }
  > 
  > fn main(): i32 {
  >     const a = gpa_case()
  >     if a != 0 { return a }
  >     const b = rest_case()
  >     if b != 0 { return b }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run grow_slice.va 2>/dev/null; echo exit=$?
  exit=42
