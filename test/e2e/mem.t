Mem stage 1: allocator contract, typed helpers, validity gates, unsafe
gating, copy length panic in every mode, and the validity intrinsics.

Typed allocation, resize/remap returning ?[]T, failed resize/remap
leaving the original valid, grow fallback, empty dangling allocations,
overflow and bad alignment as OutOfMemory, zeroed alloc_bytes,
overlap-safe copy, safe byte reinterpretation, alignment and endian
helpers, search helpers, []const T, and the validity intrinsics:
  $ cat > memmain.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > struct Tight { a: u32, b: u32 }
  > type Quad = [4]u8
  > enum WithZero { None = 0, Some = 1 }
  > fn main(): i32 {
  >     var storage: [8192]u8
  >     var fx = heap.fixed(storage[0..8192])
  >     defer unsafe { fx.deinit() }
  >     var alloc = fx.allocator()
  >     if !mem.is_valid_allocator(alloc) { return 1 }
  >     if mem.max_align < @align_of(usize) { return 2 }
  >     // typed alloc is zeroed, resize returns ?[]T and zeroes grown space
  >     var xs = mem.alloc_slice(i32, alloc, 4)
  >     if @is_error(xs) { return 3 }
  >     if xs[0] != 0 || xs[3] != 0 { return 4 }
  >     var xs_owned = xs
  >     xs_owned[0] = 7
  >     xs_owned[3] = 9
  >     var grown = unsafe { mem.resize_slice(i32, alloc, xs_owned, 8) }
  >     if grown == null { return 5 }
  >     var ys = grown.?
  >     if ys.len != usize(8) || ys[0] != 7 || ys[3] != 9 || ys[7] != 0 { return 6 }
  >     // remap shrink in place
  >     var shrunk = unsafe { mem.remap_slice(i32, alloc, ys, 2) }
  >     if shrunk == null { return 7 }
  >     var zs = shrunk.?
  >     if zs.len != usize(2) || zs[0] != 7 { return 8 }
  >     unsafe { mem.free_slice(i32, alloc, zs) }
  >     // failed resize/remap leave the original valid: resize a block
  >     // that is not the last allocation on a fixed allocator
  >     var a1 = mem.alloc_slice(i32, alloc, 2)
  >     if @is_error(a1) { return 9 }
  >     var a1_owned = a1
  >     a1_owned[0] = 11
  >     var a2 = mem.alloc_slice(i32, alloc, 2)
  >     if @is_error(a2) { return 10 }
  >     var failed = unsafe { mem.resize_slice(i32, alloc, a1_owned, 64) }
  >     if failed != null { return 11 }
  >     if a1_owned[0] != 11 { return 12 }
  >     var failed2 = unsafe { mem.remap_slice(i32, alloc, a1_owned, 64) }
  >     if failed2 != null { return 13 }
  >     if a1_owned[0] != 11 { return 14 }
  >     // grow falls back to allocate-and-copy
  >     var grown2 = unsafe { mem.grow_slice(i32, alloc, a1_owned, 6) }
  >     if @is_error(grown2) { return 15 }
  >     if grown2.len != usize(6) || grown2[0] != 11 || grown2[5] != 0 { return 16 }
  >     unsafe { mem.free_slice(i32, alloc, grown2) }
  >     unsafe { mem.free_slice(i32, alloc, a2) }
  >     // create/destroy, dupe
  >     var one = mem.create(i32, alloc)
  >     if @is_error(one) { return 17 }
  >     if one[0] != 0 { return 18 }
  >     var one_owned = one
  >     one_owned[0] = 5
  >     unsafe { mem.destroy(i32, alloc, one_owned) }
  >     var src: [3]i32 = [1, 2, 3]
  >     var copy_of = mem.dupe(i32, alloc, src[0..3])
  >     if @is_error(copy_of) { return 19 }
  >     if copy_of[2] != 3 { return 20 }
  >     unsafe { mem.free_slice(i32, alloc, copy_of) }
  >     var text = mem.dupe_str(alloc, "hello")
  >     if @is_error(text) { return 21 }
  >     if text != "hello" { return 22 }
  >     unsafe { mem.free_str(alloc, text) }
  >     // empty allocations are dangling, never null, and free is a no-op
  >     var empty = mem.alloc_slice(i32, alloc, 0)
  >     if @is_error(empty) { return 23 }
  >     if empty.len != usize(0) { return 24 }
  >     if unsafe { mem.ptr_from_slice(i32, empty) } == null { return 25 }
  >     unsafe { mem.free_slice(i32, alloc, empty) }
  >     var empty_bytes = mem.alloc_bytes(alloc, 0, 8)
  >     if @is_error(empty_bytes) { return 26 }
  >     if empty_bytes == null { return 27 }
  >     // overflow and bad alignment are OutOfMemory, not wraps
  >     var huge = mem.alloc_slice(u64, alloc, usize(18446744073709551615) / 4)
  >     if !@is_error(huge) { return 28 }
  >     var bad_align = mem.alloc_bytes(alloc, 16, 3)
  >     if !@is_error(bad_align) { return 29 }
  >     var zero_align = mem.alloc_bytes(alloc, 16, 0)
  >     if !@is_error(zero_align) { return 30 }
  >     // alloc_bytes is zeroed
  >     var raw = mem.alloc_bytes(alloc, 32, 8)
  >     if @is_error(raw) { return 31 }
  >     if unsafe { raw[0] } != 0 || unsafe { raw[31] } != 0 { return 32 }
  >     unsafe { mem.free_bytes(alloc, raw, 32, 8) }
  >     // copy is overlap-safe both ways
  >     var buf: [8]u8 = [1, 2, 3, 4, 5, 6, 7, 8]
  >     mem.copy(u8, buf[2..8], buf[0..6])
  >     if buf[2] != 1 || buf[7] != 6 { return 33 }
  >     mem.copy(u8, buf[0..6], buf[2..8])
  >     if buf[0] != 1 || buf[5] != 6 { return 34 }
  >     // byte reinterpretation, safe forms
  >     var words: [2]u32 = [0x04030201, 0x08070605]
  >     var as_bytes = mem.slice_as_bytes(u32, words[0..2])
  >     if as_bytes.len != usize(8) || as_bytes[0] != 1 || as_bytes[4] != 5 { return 35 }
  >     var back = mem.bytes_as_slice(u32, as_bytes)
  >     if back == null { return 36 }
  >     if back.?[1] != 0x08070605 { return 37 }
  >     var short = mem.bytes_as_slice(u32, as_bytes[0..3])
  >     if short != null { return 38 }
  >     var tight: [1]Tight = [Tight { a: 1, b: 2 }]
  >     if mem.slice_as_bytes(Tight, tight[0..1]).len != usize(8) { return 39 }
  >     var quads: [1][4]u8 = [[9, 8, 7, 6]]
  >     if mem.slice_as_bytes(Quad, quads[0..1])[0] != 9 { return 40 }
  >     // zeroed / intrinsics / const slices
  >     if mem.zeroed(WithZero) != WithZero.None { return 41 }
  >     if !@is_zero_valid(i32) || @is_zero_valid(*i32) { return 42 }
  >     if !@is_any_bits_valid(u32) || @is_any_bits_valid(bool) { return 43 }
  >     const hello: []const u8 = mem.bytes_from_str("hello")
  >     if hello.len != usize(5) || hello[0] != 104 { return 44 }
  >     var mutable: [3]u8 = [1, 2, 3]
  >     const view: []const u8 = mutable[0..3]
  >     if view[2] != 3 { return 45 }
  >     // alignment helpers and endian
  >     if mem.align_up_checked(13, 8).? != usize(16) { return 46 }
  >     if mem.align_up_checked(13, 3) != null { return 47 }
  >     if mem.align_down(13, 8) != usize(8) { return 48 }
  >     var endian_buf: [8]u8
  >     mem.write_u32_le(endian_buf[0..8], 0x04030201)
  >     if endian_buf[0] != 1 || mem.read_u32_le(endian_buf[0..8]) != 0x04030201 { return 49 }
  >     mem.write_u64_be(endian_buf[0..8], 0x0102030405060708)
  >     if endian_buf[0] != 1 || mem.read_u64_be(endian_buf[0..8]) != 0x0102030405060708 { return 50 }
  >     mem.write_usize_le(endian_buf[0..8], usize(7))
  >     if mem.read_usize_le(endian_buf[0..8]) != usize(7) { return 51 }
  >     mem.write_u16_be(endian_buf[0..8], u16(0x0102))
  >     if mem.read_u16_be(endian_buf[0..8]) != 0x0102 { return 52 }
  >     // search helpers
  >     var hay: [5]i32 = [3, 1, 4, 1, 5]
  >     if mem.index_of(i32, hay[0..5], 4).? != usize(2) { return 53 }
  >     if mem.count(i32, hay[0..5], 1) != usize(2) { return 54 }
  >     if !mem.contains(i32, hay[0..5], 5) { return 55 }
  >     if !mem.starts_with(i32, hay[0..5], hay[0..2]) { return 56 }
  >     if !mem.ends_with(i32, hay[0..5], hay[3..5]) { return 57 }
  >     if mem.index_of_slice(i32, hay[0..5], hay[1..3]).? != usize(1) { return 58 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run memmain.va 2>/dev/null; echo exit=$?
  exit=42

Zero-valid and any-bit-pattern-valid enforcement, including through a
generic wrapper, and writing through a []const T view:
  $ cat > zeroed_ptr.va <<'EOF'
  > const mem = @import("mem")
  > type IntPtr = *i32
  > fn main(): i32 { const x = mem.zeroed(IntPtr)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check zeroed_ptr.va 2>&1 | grep -c "all-zero bytes are a valid value"; ../../src/main.exe check zeroed_ptr.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > zeroed_enum.va <<'EOF'
  > const mem = @import("mem")
  > enum NoZero { A = 1, B = 2 }
  > fn main(): i32 { const x = mem.zeroed(NoZero)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check zeroed_enum.va 2>&1 | grep -c "no variant with discriminant 0"; ../../src/main.exe check zeroed_enum.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > zeroed_field.va <<'EOF'
  > const mem = @import("mem")
  > struct Bad { p: *i32, n: i32 }
  > fn main(): i32 { const x = mem.zeroed(Bad)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check zeroed_field.va 2>&1 | grep -c 'field `p`'; ../../src/main.exe check zeroed_field.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > alloc_allocator.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var storage: [256]u8
  >     var fx = heap.fixed(storage[0..256])
  >     defer unsafe { fx.deinit() }
  >     var alloc = fx.allocator()
  >     var xs = mem.alloc_slice(mem.Allocator, alloc, 1)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check alloc_allocator.va 2>&1 | grep -c "all-zero bytes are a valid value"; ../../src/main.exe check alloc_allocator.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > bytes_bool.va <<'EOF'
  > const mem = @import("mem")
  > fn main(): i32 {
  >     var bytes: [1]u8 = [1]
  >     var xs = mem.bytes_as_slice(bool, bytes[0..1])
  >     return 42 }
  > EOF
  $ ../../src/main.exe check bytes_bool.va 2>&1 | grep -c "every bit pattern is a valid value"; ../../src/main.exe check bytes_bool.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > bytes_enum.va <<'EOF'
  > const mem = @import("mem")
  > enum Color { Red, Green }
  > fn main(): i32 {
  >     var bytes: [4]u8
  >     var xs = mem.bytes_as_slice(Color, bytes[0..4])
  >     return 42 }
  > EOF
  $ ../../src/main.exe check bytes_enum.va 2>&1 | grep -c "every bit pattern is a valid value"; ../../src/main.exe check bytes_enum.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > slice_bool.va <<'EOF'
  > const mem = @import("mem")
  > fn main(): i32 {
  >     var flags: [2]bool = [true, false]
  >     var bytes = mem.slice_as_bytes(bool, flags[0..2])
  >     return 42 }
  > EOF
  $ ../../src/main.exe check slice_bool.va 2>&1 | grep -c "every bit pattern is a valid value"; ../../src/main.exe check slice_bool.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > slice_padded.va <<'EOF'
  > const mem = @import("mem")
  > struct Padded { a: u8, b: u32 }
  > fn main(): i32 {
  >     var items: [1]Padded = [Padded { a: 1, b: 2 }]
  >     var bytes = mem.slice_as_bytes(Padded, items[0..1])
  >     return 42 }
  > EOF
  $ ../../src/main.exe check slice_padded.va 2>&1 | grep -c "padding"; ../../src/main.exe check slice_padded.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > wrapper_zeroed.va <<'EOF'
  > const mem = @import("mem")
  > enum NoZero { A = 1, B = 2 }
  > fn make(T: type): T { return mem.zeroed(T) }
  > fn main(): i32 { const x = make(NoZero)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check wrapper_zeroed.va 2>&1 | grep -c "no variant with discriminant 0"; ../../src/main.exe check wrapper_zeroed.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > const_write.va <<'EOF'
  > fn main(): i32 {
  >     var buf: [3]u8 = [1, 2, 3]
  >     const view: []const u8 = buf[0..3]
  >     view[0] = 9
  >     return 42 }
  > EOF
  $ ../../src/main.exe check const_write.va 2>&1 | grep -c "error"; ../../src/main.exe check const_write.va 2>/dev/null; echo exit=$?
  1
  exit=1

Safe code cannot reach uninitialized memory: raw vtable fields, raw
byte helpers, and unchecked view constructors all require unsafe:
  $ cat > gate_slice_from_ptr.va <<'EOF'
  > const mem = @import("mem")
  > fn main(): i32 {
  >     var buf: [3]u8 = [1, 2, 3]
  >     var xs = mem.slice_from_ptr(u8, mem.ptr_from_slice(u8, buf[0..3]), 3)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check gate_slice_from_ptr.va 2>&1 | grep -c "requires an unsafe block"; ../../src/main.exe check gate_slice_from_ptr.va 2>/dev/null; echo exit=$?
  2
  exit=1
  $ cat > gate_str_unchecked.va <<'EOF'
  > const mem = @import("mem")
  > fn main(): i32 {
  >     var buf: [3]u8 = [104, 105, 33]
  >     const s = mem.str_from_bytes_unchecked(buf[0..3])
  >     return 42 }
  > EOF
  $ ../../src/main.exe check gate_str_unchecked.va 2>&1 | grep -c "requires an unsafe block"; ../../src/main.exe check gate_str_unchecked.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > gate_alloc_uninit.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var storage: [256]u8
  >     var fx = heap.fixed(storage[0..256])
  >     defer unsafe { fx.deinit() }
  >     var alloc = fx.allocator()
  >     var xs = mem.alloc_slice_uninit(i32, alloc, 4)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check gate_alloc_uninit.va 2>&1 | grep -c "requires an unsafe block"; ../../src/main.exe check gate_alloc_uninit.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > gate_create_uninit.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var storage: [256]u8
  >     var fx = heap.fixed(storage[0..256])
  >     defer unsafe { fx.deinit() }
  >     var alloc = fx.allocator()
  >     var x = mem.create_uninit(i32, alloc)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check gate_create_uninit.va 2>&1 | grep -c "requires an unsafe block"; ../../src/main.exe check gate_create_uninit.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > gate_alloc_bytes_uninit.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var storage: [256]u8
  >     var fx = heap.fixed(storage[0..256])
  >     defer unsafe { fx.deinit() }
  >     var alloc = fx.allocator()
  >     var raw = mem.alloc_bytes_uninit(alloc, 16, 8)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check gate_alloc_bytes_uninit.va 2>&1 | grep -c "requires an unsafe block"; ../../src/main.exe check gate_alloc_bytes_uninit.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > gate_free_bytes.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var storage: [256]u8
  >     var fx = heap.fixed(storage[0..256])
  >     defer unsafe { fx.deinit() }
  >     var alloc = fx.allocator()
  >     var raw = mem.alloc_bytes(alloc, 16, 8)
  >     if @is_error(raw) { return 1 }
  >     mem.free_bytes(alloc, raw, 16, 8)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check gate_free_bytes.va 2>&1 | grep -c "requires an unsafe block"; ../../src/main.exe check gate_free_bytes.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > gate_resize_bytes.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var storage: [256]u8
  >     var fx = heap.fixed(storage[0..256])
  >     defer unsafe { fx.deinit() }
  >     var alloc = fx.allocator()
  >     var raw = mem.alloc_bytes(alloc, 16, 8)
  >     if @is_error(raw) { return 1 }
  >     const ok = mem.resize_bytes(alloc, raw, 16, 32, 8)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check gate_resize_bytes.va 2>&1 | grep -c "requires an unsafe block"; ../../src/main.exe check gate_resize_bytes.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > gate_remap_bytes.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var storage: [256]u8
  >     var fx = heap.fixed(storage[0..256])
  >     defer unsafe { fx.deinit() }
  >     var alloc = fx.allocator()
  >     var raw = mem.alloc_bytes(alloc, 16, 8)
  >     if @is_error(raw) { return 1 }
  >     var moved = mem.remap_bytes(alloc, raw, 16, 32, 8)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check gate_remap_bytes.va 2>&1 | grep -c "requires an unsafe block"; ../../src/main.exe check gate_remap_bytes.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > gate_vtable_alloc.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var storage: [256]u8
  >     var fx = heap.fixed(storage[0..256])
  >     defer unsafe { fx.deinit() }
  >     var alloc = fx.allocator()
  >     var raw = mem.allocator_raw_alloc(alloc, 16, 8)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check gate_vtable_alloc.va 2>&1 | grep -c "requires an unsafe block"; ../../src/main.exe check gate_vtable_alloc.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > gate_vtable_resize.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var storage: [256]u8
  >     var fx = heap.fixed(storage[0..256])
  >     defer unsafe { fx.deinit() }
  >     var alloc = fx.allocator()
  >     var raw = mem.alloc_bytes(alloc, 16, 8)
  >     if @is_error(raw) { return 1 }
  >     const ok = mem.allocator_raw_resize(alloc, raw, 16, 32, 8)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check gate_vtable_resize.va 2>&1 | grep -c "requires an unsafe block"; ../../src/main.exe check gate_vtable_resize.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > gate_vtable_remap.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var storage: [256]u8
  >     var fx = heap.fixed(storage[0..256])
  >     defer unsafe { fx.deinit() }
  >     var alloc = fx.allocator()
  >     var raw = mem.alloc_bytes(alloc, 16, 8)
  >     if @is_error(raw) { return 1 }
  >     var moved = mem.allocator_raw_remap(alloc, raw, 16, 32, 8)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check gate_vtable_remap.va 2>&1 | grep -c "requires an unsafe block"; ../../src/main.exe check gate_vtable_remap.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > gate_vtable_free.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var storage: [256]u8
  >     var fx = heap.fixed(storage[0..256])
  >     defer unsafe { fx.deinit() }
  >     var alloc = fx.allocator()
  >     var raw = mem.alloc_bytes(alloc, 16, 8)
  >     if @is_error(raw) { return 1 }
  >     mem.allocator_raw_free(alloc, raw, 16, 8)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check gate_vtable_free.va 2>&1 | grep -c "requires an unsafe block"; ../../src/main.exe check gate_vtable_free.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > gate_bytes_unchecked.va <<'EOF'
  > const mem = @import("mem")
  > fn main(): i32 {
  >     var bytes: [1]u8 = [1]
  >     var xs = mem.bytes_as_slice_unchecked(bool, bytes[0..1])
  >     return 42 }
  > EOF
  $ ../../src/main.exe check gate_bytes_unchecked.va 2>&1 | grep -c "requires an unsafe block"; ../../src/main.exe check gate_bytes_unchecked.va 2>/dev/null; echo exit=$?
  1
  exit=1

The same operations inside unsafe compile:
  $ cat > unsafe_ok.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var storage: [256]u8
  >     var fx = heap.fixed(storage[0..256])
  >     defer unsafe { fx.deinit() }
  >     var alloc = fx.allocator()
  >     var raw = unsafe { mem.allocator_raw_alloc(alloc, 16, 8) }
  >     if @is_error(raw) { return 1 }
  >     var xs = unsafe { mem.slice_from_ptr(u8, raw, 16) }
  >     xs[0] = 104
  >     const s = unsafe { mem.str_from_bytes_unchecked(xs[0..1]) }
  >     if s != "h" { return 2 }
  >     unsafe { mem.allocator_raw_free(alloc, raw, 16, 8) }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run unsafe_ok.va 2>/dev/null; echo exit=$?
  exit=42

copy with unequal lengths panics in every optimize mode, including
release-fast:
  $ cat > copy_bad.va <<'EOF'
  > const mem = @import("mem")
  > fn main(): i32 {
  >     var dst: [2]u8 = [0, 0]
  >     var src: [3]u8 = [1, 2, 3]
  >     mem.copy(u8, dst[0..2], src[0..3])
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run --mode debug copy_bad.va 2>/dev/null; echo exit=$?
  exit=101
  $ ../../src/main.exe run --mode release-safe copy_bad.va 2>/dev/null; echo exit=$?
  exit=101
  $ ../../src/main.exe run --mode release-fast copy_bad.va 2>/dev/null; echo exit=$?
  exit=101
  $ ../../src/main.exe run --mode release-small copy_bad.va 2>/dev/null; echo exit=$?
  exit=101

Allocators pass by value: the old pointer spelling is a plain type error
naming both types, with no address-of needed at any call site:
  $ cat > alloc_by_value.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var storage: [256]u8
  >     var fx = heap.fixed(storage[0..256])
  >     defer unsafe { fx.deinit() }
  >     var alloc = fx.allocator()
  >     var xs = mem.alloc_slice(i32, &alloc, 4)
  >     return 42 }
  > EOF
  $ ../../src/main.exe check alloc_by_value.va 2>&1 | grep -c "expected mem.Allocator, found \*mem.Allocator"; ../../src/main.exe check alloc_by_value.va 2>/dev/null; echo exit=$?
  1
  exit=1

Allocator fields are private: a forged struct literal is rejected naming
the raw constructor, direct field reads are rejected naming the raw
dispatch, and owner fields are rejected naming their accessor. Plain
data (GpaStats, DebugConfig) keeps public fields:
  $ cat > forged_allocator.va <<'EOF'
  > const mem = @import("mem")
  > fn my_alloc(ctx: *u8, len: usize, align: usize): [*]u8 | mem.AllocError {
  >     return mem.AllocError.OutOfMemory
  > }
  > fn my_resize(ctx: *u8, buf: [*]u8, old: usize, new: usize, align: usize): bool { return false }
  > fn my_remap(ctx: *u8, buf: [*]u8, old: usize, new: usize, align: usize): ?[*]u8 { return null }
  > fn my_free(ctx: *u8, buf: [*]u8, len: usize, align: usize): void { return }
  > fn main(): i32 {
  >     var ctx: [1]u8
  >     var alloc = mem.Allocator { ctx: &ctx[0], alloc: my_alloc, resize: my_resize, remap: my_remap, free: my_free }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check forged_allocator.va 2>&1 | grep -c "cannot be forged with a struct literal.*allocator_from_raw"; ../../src/main.exe check forged_allocator.va 2>/dev/null; echo exit=$?
  5
  exit=1
  $ cat > raw_allocator_ok.va <<'EOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var storage: [256]u8
  >     var fx = heap.fixed(storage[0..256])
  >     defer unsafe { fx.deinit() }
  >     var alloc = fx.allocator()
  >     var raw = unsafe { mem.allocator_raw_alloc(alloc, 16, 8) }
  >     if @is_error(raw) { return 1 }
  >     unsafe { mem.allocator_raw_free(alloc, raw, 16, 8) }
  >     var stats = heap.GpaStats { live_bytes: 1, live_allocations: 2, pages_held: 3 }
  >     if stats.live_bytes + stats.live_allocations + stats.pages_held != 6 { return 2 }
  >     var config = heap.DebugConfig { poison: true, canary: false }
  >     if !config.poison || config.canary { return 3 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run raw_allocator_ok.va 2>/dev/null; echo exit=$?
  exit=42
  $ cat > private_field.va <<'EOF'
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var dbg = heap.debug(heap.page())
  >     return i32(dbg.violations)
  > }
  > EOF
  $ ../../src/main.exe check private_field.va 2>&1 | grep -c "field .violations. of .DebugAllocator. is not .pub..*violations.* accessor"; ../../src/main.exe check private_field.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > private_ctx.va <<'EOF'
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var alloc = heap.page()
  >     var ctx = alloc.ctx
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check private_ctx.va 2>&1 | grep -c "field .ctx. of .Allocator. is not .pub..*allocator_from_raw"; ../../src/main.exe check private_ctx.va 2>/dev/null; echo exit=$?
  1
  exit=1
