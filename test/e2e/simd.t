SIMD stage 1: vec type form, layout, literals, splat, indexing,
elementwise and saturating ops, masks, bit_cast, alignment.

  $ cat > mask.va <<'EOF'
  > fn main(): i32 {
  >     const m = vec(bool, 16) { true, false, true, false, false, false, false, false,
  >                              false, false, false, false, false, false, false, true }
  >     if @size_of(vec(bool, 16)) != 2 { return 1 }
  >     if @align_of(vec(bool, 16)) != 1 { return 2 }
  >     if @size_of(vec(bool, 4)) != 1 { return 3 }
  >     const bits: u16 = @bit_cast(m)
  >     if bits != 0x8005 { return 4 }
  >     const bytes: [2]u8 = @bit_cast(m)
  >     if bytes[0] != 5 || bytes[1] != 128 { return 5 }
  >     var n = vec(bool, 4) { false, false, false, false }
  >     n[2] = true
  >     const packed: [1]u8 = @bit_cast(n)
  >     if packed[0] != 4 { return 6 }
  >     if !n[2] || n[0] { return 7 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run mask.va; echo "exit=$?"
  exit=42
  $ cat > sat.va <<'EOF'
  > fn main(): i32 {
  >     const a = vec(i8, 4) { 100, -100, 10, -10 }
  >     const b = vec(i8, 4) { 100, -100, 5, -5 }
  >     const s = a +| b
  >     if s[0] != 127 || s[1] != -128 || s[2] != 15 || s[3] != -15 { return 1 }
  >     const p = a *| b
  >     if p[0] != 127 || p[1] != 127 || p[2] != 50 || p[3] != 50 { return 2 }
  >     var v = a
  >     v -|= b
  >     if v[0] != 0 || v[1] != 0 || v[2] != 5 || v[3] != -5 { return 3 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run sat.va; echo "exit=$?"
  exit=42
  $ cat > ops.va <<'EOF'
  > fn main(): i32 {
  >     const a = vec(i32, 4) { 1, 2, 3, 4 }
  >     const b = @splat(vec(i32, 4), 10)
  >     const c = a + b
  >     if c[0] != 11 || c[3] != 14 { return 1 }
  >     const d = c * a
  >     if d[1] != 24 || d[2] != 39 { return 2 }
  >     var e = a
  >     e[1] = 20
  >     if e[1] != 20 { return 3 }
  >     const m = a < b
  >     if !m[0] || !m[3] { return 4 }
  >     const f = vec(f32, 4) { 1.5, 2.5, 3.5, 4.5 }
  >     const g = f + f
  >     if g[2] != 7.0 { return 5 }
  >     if @size_of(vec(f64, 8)) != 64 { return 6 }
  >     if @align_of(vec(f64, 8)) != 64 { return 7 }
  >     if @align_of(vec(i32, 4)) != 16 { return 8 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run ops.va; echo "exit=$?"
  exit=42
  $ cat > align.va <<'EOF'
  > const heap = @import("heap")
  > const mem = @import("mem")
  > fn aligned64(p: [*]u8): bool {
  >     const addr: usize = unsafe { @ptr_cast(p) }
  >     return addr % 64 == 0
  > }
  > fn main(): i32 {
  >     if mem.max_align != 64 { return 3 }
  >     var gpa = heap.gpa()
  >     const a = mem.alloc_slice(vec(f64, 8), gpa.allocator(), 1)
  >     if @is_error(a) { return 4 }
  >     const ap: [*]u8 = unsafe { @ptr_cast(mem.ptr_from_slice(vec(f64, 8), a)) }
  >     if !aligned64(ap) { return 5 }
  >     const b = mem.alloc_slice(vec(f64, 8), heap.page(), 1)
  >     if @is_error(b) { return 6 }
  >     const bp: [*]u8 = unsafe { @ptr_cast(mem.ptr_from_slice(vec(f64, 8), b)) }
  >     if !aligned64(bp) { return 7 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run align.va; echo "exit=$?"
  exit=42
  $ cat > badlanes.va <<'EOF'
  > fn main(): i32 {
  >     const v: vec(i32, 3) = @splat(vec(i32, 3), 1)
  >     return v[0]
  > }
  > EOF
  $ ../../src/main.exe run badlanes.va 2>&1 | head -1; echo "exit=$?"
  error[E0317]: vector lane count must be a power of two between 2 and 64, got 3
  exit=0
  $ cat > broadcast.va <<'EOF'
  > fn main(): i32 {
  >     const v = vec(i32, 4) { 1, 2, 3, 4 }
  >     const w = v + 1
  >     return w[0]
  > }
  > EOF
  $ ../../src/main.exe run broadcast.va 2>&1 | head -1
  error[E0305]: cannot add i32 to vec(i32, 4). Broadcast the scalar first: v + @splat(vec(i32, 4), 1)
