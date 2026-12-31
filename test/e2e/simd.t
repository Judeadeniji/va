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
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
     --> ops.va:15:8
     |
  15 |     if g[2] != 7.0 { return 5 }
     |        ^^^^^^^^^^^
  exit=42
  $ cat > align.va <<'EOF'
  > const heap = @import("heap")
  > const mem = @import("mem")
  > const testing = @import("testing")
  > fn check64(alloc: mem.Allocator): bool {
  >     const a = mem.alloc_slice(vec(f64, 8), alloc, 1)
  >     if @is_error(a) { return false }
  >     const p: [*]u8 = unsafe { @ptr_cast(mem.ptr_from_slice(vec(f64, 8), a)) }
  >     const addr: usize = unsafe { @ptr_cast(p) }
  >     return addr % 64 == 0
  > }
  > fn main(): i32 {
  >     if mem.max_align != 64 { return 1 }
  >     var storage: [8192]u8
  >     var fx = heap.fixed(storage[1..8192])
  >     defer unsafe { fx.deinit() }
  >     if !check64(fx.allocator()) { return 2 }
  >     if !check64(heap.page()) { return 3 }
  >     const ar0 = heap.arena(heap.page(), 128)
  >     if @is_error(ar0) { return 4 }
  >     var arena = ar0
  >     defer unsafe { arena.deinit() }
  >     if !check64(arena.allocator()) { return 5 }
  >     var gpa = heap.gpa()
  >     defer unsafe { _ = gpa.deinit() }
  >     if !check64(gpa.allocator()) { return 6 }
  >     var dbg = heap.debug(heap.page())
  >     defer unsafe { _ = dbg.deinit() }
  >     if !check64(dbg.allocator()) { return 7 }
  >     var failing = testing.failing(heap.page(), 100)
  >     defer unsafe { failing.deinit() }
  >     if !check64(failing.allocator()) { return 8 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run --mode debug align.va; echo "exit=$?"
  exit=42
  $ ../../src/main.exe run --mode release-safe align.va; echo "exit=$?"
  exit=42
  $ ../../src/main.exe run --mode release-fast align.va; echo "exit=$?"
  exit=42
  $ ../../src/main.exe run --mode release-small align.va; echo "exit=$?"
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

SIMD stage 2, part 1: safe slice load/store is bounds-checked in
every mode, a read-only slice rejects stores, and raw or unaligned
vector access requires unsafe. The bounds program is the design's
section 12 test 1 (with io.IoError, the current error type name);
the pass case is its unaligned-offset companion.

  $ cat > loadstore.va <<'EOF'
  > fn main(): i32 {
  >     var xs: [8]f32 = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0]
  >     const v = @vec_load(vec(f32, 4), xs[0..8], 1)
  >     if v[0] != 2.0 || v[1] != 3.0 || v[2] != 4.0 || v[3] != 5.0 { return 1 }
  >     @vec_store(xs[0..8], 2, vec(f32, 4) { 9.0, 10.0, 11.0, 12.0 })
  >     if xs[2] != 9.0 || xs[5] != 12.0 || xs[6] != 7.0 { return 2 }
  >     const w = @vec_load(vec(f32, 4), xs[0..8], 4)
  >     if w[3] != 8.0 { return 3 }
  >     var flags: [6]bool = [true, false, true, true, false, true]
  >     const m = @vec_load(vec(bool, 4), flags[0..6], 1)
  >     if m[0] || !m[1] || !m[2] || m[3] { return 4 }
  >     @vec_store(flags[0..6], 2, vec(bool, 4) { false, false, true, false })
  >     if flags[2] || flags[3] || !flags[4] || flags[5] { return 5 }
  >     const ro: [4]f32 = [1.0, 2.0, 3.0, 4.0]
  >     const u = @vec_load(vec(f32, 4), ro[0..4], 0)
  >     if u[3] != 4.0 { return 6 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run loadstore.va; echo "exit=$?"
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
    --> loadstore.va:2:9
    |
  2 |     var xs: [8]f32 = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0]
    |         ^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> loadstore.va:4:8
    |
  4 |     if v[0] != 2.0 || v[1] != 3.0 || v[2] != 4.0 || v[3] != 5.0 { return 1 }
    |        ^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> loadstore.va:4:23
    |
  4 |     if v[0] != 2.0 || v[1] != 3.0 || v[2] != 4.0 || v[3] != 5.0 { return 1 }
    |                       ^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> loadstore.va:4:38
    |
  4 |     if v[0] != 2.0 || v[1] != 3.0 || v[2] != 4.0 || v[3] != 5.0 { return 1 }
    |                                      ^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> loadstore.va:4:53
    |
  4 |     if v[0] != 2.0 || v[1] != 3.0 || v[2] != 4.0 || v[3] != 5.0 { return 1 }
    |                                                     ^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> loadstore.va:6:8
    |
  6 |     if xs[2] != 9.0 || xs[5] != 12.0 || xs[6] != 7.0 { return 2 }
    |        ^^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> loadstore.va:6:24
    |
  6 |     if xs[2] != 9.0 || xs[5] != 12.0 || xs[6] != 7.0 { return 2 }
    |                        ^^^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> loadstore.va:6:41
    |
  6 |     if xs[2] != 9.0 || xs[5] != 12.0 || xs[6] != 7.0 { return 2 }
    |                                         ^^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> loadstore.va:8:8
    |
  8 |     if w[3] != 8.0 { return 3 }
    |        ^^^^^^^^^^^
  warning[W0022]: `flags` is declared with `var` but never changed; use `const` so readers know it stays put
    --> loadstore.va:9:9
    |
  9 |     var flags: [6]bool = [true, false, true, true, false, true]
    |         ^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
     --> loadstore.va:16:8
     |
  16 |     if u[3] != 4.0 { return 6 }
     |        ^^^^^^^^^^^
  exit=42
  $ ../../src/main.exe run --mode release-fast loadstore.va; echo "exit=$?"
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
    --> loadstore.va:2:9
    |
  2 |     var xs: [8]f32 = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0]
    |         ^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> loadstore.va:4:8
    |
  4 |     if v[0] != 2.0 || v[1] != 3.0 || v[2] != 4.0 || v[3] != 5.0 { return 1 }
    |        ^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> loadstore.va:4:23
    |
  4 |     if v[0] != 2.0 || v[1] != 3.0 || v[2] != 4.0 || v[3] != 5.0 { return 1 }
    |                       ^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> loadstore.va:4:38
    |
  4 |     if v[0] != 2.0 || v[1] != 3.0 || v[2] != 4.0 || v[3] != 5.0 { return 1 }
    |                                      ^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> loadstore.va:4:53
    |
  4 |     if v[0] != 2.0 || v[1] != 3.0 || v[2] != 4.0 || v[3] != 5.0 { return 1 }
    |                                                     ^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> loadstore.va:6:8
    |
  6 |     if xs[2] != 9.0 || xs[5] != 12.0 || xs[6] != 7.0 { return 2 }
    |        ^^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> loadstore.va:6:24
    |
  6 |     if xs[2] != 9.0 || xs[5] != 12.0 || xs[6] != 7.0 { return 2 }
    |                        ^^^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> loadstore.va:6:41
    |
  6 |     if xs[2] != 9.0 || xs[5] != 12.0 || xs[6] != 7.0 { return 2 }
    |                                         ^^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> loadstore.va:8:8
    |
  8 |     if w[3] != 8.0 { return 3 }
    |        ^^^^^^^^^^^
  warning[W0022]: `flags` is declared with `var` but never changed; use `const` so readers know it stays put
    --> loadstore.va:9:9
    |
  9 |     var flags: [6]bool = [true, false, true, true, false, true]
    |         ^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
     --> loadstore.va:16:8
     |
  16 |     if u[3] != 4.0 { return 6 }
     |        ^^^^^^^^^^^
  exit=42
  $ cat > vecbounds.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > fn main(): void | io.IoError {
  >     const xs: [3]f32 = [1.0, 2.0, 3.0]
  >     const v = @vec_load(vec(f32, 4), xs[0..3], 0)
  >     fmt.println("{}", [v[0]])?
  > }
  > EOF
  $ ../../src/main.exe run vecbounds.va > out.txt 2>&1; echo "exit=$?"; head -1 out.txt
  exit=101
  thread 0 panicked: index out of bounds: vector offset 0 with 4 lanes exceeds slice length 3 at vecbounds.va:5:15
  $ ../../src/main.exe run --mode release-safe vecbounds.va > out.txt 2>&1; echo "exit=$?"; head -1 out.txt
  exit=101
  thread 0 panicked: index out of bounds: vector offset 0 with 4 lanes exceeds slice length 3 at vecbounds.va:5:15
  $ ../../src/main.exe run --mode release-fast vecbounds.va > out.txt 2>&1; echo "exit=$?"; head -1 out.txt
  exit=101
  thread 0 panicked: index out of bounds: vector offset 0 with 4 lanes exceeds slice length 3 at vecbounds.va:5:15
  $ cat > vecneg.va <<'EOF'
  > fn main(): i32 {
  >     const xs: [4]f32 = [1.0, 2.0, 3.0, 4.0]
  >     const off: i32 = 0 - 1
  >     _ = @vec_load(vec(f32, 4), xs[0..4], off)
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe run --mode release-fast vecneg.va > out.txt 2>&1; echo "exit=$?"; head -1 out.txt
  exit=101
  thread 0 panicked: index out of bounds: vector offset -1 with 4 lanes exceeds slice length 4 at vecneg.va:4:9
  $ cat > conststore.va <<'EOF'
  > fn main(): i32 {
  >     const xs: [4]f32 = [1.0, 2.0, 3.0, 4.0]
  >     @vec_store(xs[0..4], 0, vec(f32, 4) { 5.0, 6.0, 7.0, 8.0 })
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check conststore.va 2>&1 | head -1
  error[E0318]: cannot store into a read-only slice: @vec_store needs []f32, got []const f32
  $ cat > rawload.va <<'EOF'
  > fn main(): i32 {
  >     var v = vec(f32, 4) { 1.0, 2.0, 3.0, 4.0 }
  >     const p: *vec(f32, 4) = &v
  >     const w = @unaligned_load(p)
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check rawload.va 2>&1 | head -1
  error[E0400]: @unaligned_load of a vec(f32, 4) requires an unsafe block. In safe code, load from a slice with @vec_load(vec(f32, 4), xs, offset)
  $ cat > rawok.va <<'EOF'
  > fn main(): i32 {
  >     var xs: [8]f32 = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0]
  >     const p: *vec(f32, 4) = unsafe { @ptr_cast(&xs[1]) }
  >     const v = unsafe { @unaligned_load(p) }
  >     if v[0] != 2.0 || v[3] != 5.0 { return 1 }
  >     unsafe { @unaligned_store(p, vec(f32, 4) { 9.0, 10.0, 11.0, 12.0 }) }
  >     if xs[1] != 9.0 || xs[4] != 12.0 { return 2 }
  >     var m = vec(bool, 16) { true, false, true, false, false, false, false, false, false, false, false, false, false, false, false, true }
  >     var bytes: [2]u8 = [0, 0]
  >     const bp: *vec(bool, 16) = unsafe { @ptr_cast(&bytes[0]) }
  >     unsafe { @unaligned_store(bp, m) }
  >     if bytes[0] != 5 || bytes[1] != 128 { return 3 }
  >     const q = unsafe { *bp }
  >     if !q[0] || !q[15] || q[1] { return 4 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run rawok.va; echo "exit=$?"
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
    --> rawok.va:2:9
    |
  2 |     var xs: [8]f32 = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0]
    |         ^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> rawok.va:5:8
    |
  5 |     if v[0] != 2.0 || v[3] != 5.0 { return 1 }
    |        ^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> rawok.va:5:23
    |
  5 |     if v[0] != 2.0 || v[3] != 5.0 { return 1 }
    |                       ^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> rawok.va:7:8
    |
  7 |     if xs[1] != 9.0 || xs[4] != 12.0 { return 2 }
    |        ^^^^^^^^^^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    --> rawok.va:7:24
    |
  7 |     if xs[1] != 9.0 || xs[4] != 12.0 { return 2 }
    |                        ^^^^^^^^^^^^^
  warning[W0022]: `m` is declared with `var` but never changed; use `const` so readers know it stays put
    --> rawok.va:8:9
    |
  8 |     var m = vec(bool, 16) { true, false, true, false, false, false, false, false, false, false, false, false, false, false, false, true }
    |         ^
  warning[W0022]: `bytes` is declared with `var` but never changed; use `const` so readers know it stays put
    --> rawok.va:9:9
    |
  9 |     var bytes: [2]u8 = [0, 0]
    |         ^^^^^
  exit=42

SIMD stage 2, part 2: shuffle with a -1 zero lane, and select.

  $ cat > shuffle.va <<'EOF'
  > fn main(): i32 {
  >     const a = vec(i32, 4) { 1, 2, 3, 4 }
  >     const b = vec(i32, 4) { 5, 6, 7, 8 }
  >     const s = @shuffle(a, b, [0, 5, -1, 2])
  >     if s[0] != 1 || s[1] != 6 || s[2] != 0 || s[3] != 3 { return 1 }
  >     const wide = @shuffle(a, b, [0, 1, 2, 3, 4, 5, 6, 7])
  >     if wide[0] != 1 || wide[7] != 8 { return 2 }
  >     const narrow = @shuffle(a, b, [7, -1])
  >     if narrow[0] != 8 || narrow[1] != 0 { return 3 }
  >     comptime const mask: [4]i32 = [3, 2, 1, 0]
  >     const rev = @shuffle(a, b, mask)
  >     if rev[0] != 4 || rev[3] != 1 { return 4 }
  >     const m = vec(bool, 4) { true, false, true, false }
  >     const n = vec(bool, 4) { false, false, false, true }
  >     const ms = @shuffle(m, n, [0, 7, -1, 1])
  >     if !ms[0] || !ms[1] || ms[2] || ms[3] { return 5 }
  >     const picked = @select(a < @splat(vec(i32, 4), 3), a, b)
  >     if picked[0] != 1 || picked[1] != 2 || picked[2] != 7 || picked[3] != 8 { return 6 }
  >     const mpicked = @select(m, m, n)
  >     if !mpicked[0] || mpicked[1] || !mpicked[2] || !mpicked[3] { return 7 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run shuffle.va; echo "exit=$?"
  exit=42
  $ cat > badshuffle.va <<'EOF'
  > fn main(): i32 {
  >     const a = vec(i32, 4) { 1, 2, 3, 4 }
  >     const s = @shuffle(a, a, [0, 8, -1, 2])
  >     return s[0]
  > }
  > EOF
  $ ../../src/main.exe check badshuffle.va 2>&1 | head -1
  error[E0318]: @shuffle lane index 8 is out of range: use -1 for a zero lane or an index from 0 to 7
  $ cat > runtimemask.va <<'EOF'
  > fn pick(mask: [4]i32): i32 {
  >     const a = vec(i32, 4) { 1, 2, 3, 4 }
  >     const s = @shuffle(a, a, mask)
  >     return s[0]
  > }
  > fn main(): i32 { return pick([0, 1, 2, 3]) }
  > EOF
  $ ../../src/main.exe check runtimemask.va 2>&1 | head -1
  error[E0318]: @shuffle mask must be a compile-time list of lane indices, for example @shuffle(a, b, [0, 5, -1, 2])
  $ cat > oddmask.va <<'EOF'
  > fn main(): i32 {
  >     const a = vec(i32, 4) { 1, 2, 3, 4 }
  >     const s = @shuffle(a, a, [0, 1, 2])
  >     return s[0]
  > }
  > EOF
  $ ../../src/main.exe check oddmask.va 2>&1 | head -1
  error[E0318]: vector lane count must be a power of two between 2 and 64, got 3

SIMD stage 2, part 3: reductions in the fixed pairwise tree. The
first program is the design's section 12 test 4; the overflow
program is its companion.

  $ cat > reduce.va <<'EOF'
  > const math = @import("math")
  > fn main(): i32 {
  >     const v = vec(f64, 4) { 1e20, 1.0, -1e20, 1.0 }
  >     if @reduce_add(v) != 0.0 { return 1 }
  >     const w = vec(f64, 4) { 1.0, 0.0 / 0.0, 2.0, 3.0 }
  >     if !math.is_nan(@reduce_min(w)) { return 2 }
  >     if !math.is_nan(@reduce_max(w)) { return 3 }
  >     const z = vec(f64, 4) { 0.0, -0.0, 1.0, 2.0 }
  >     if @reduce_min(z) != 0.0 { return 4 }
  >     if 1.0 / @reduce_min(z) > 0.0 { return 5 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run reduce.va; echo "exit=$?"
  exit=42
  $ ../../src/main.exe run --mode release-fast reduce.va; echo "exit=$?"
  exit=42
  $ cat > reduce2.va <<'EOF'
  > const math = @import("math")
  > fn main(): i32 {
  >     const w = vec(f64, 4) { 1.0, 0.0 / 0.0, 2.0, 3.0 }
  >     if !math.is_nan(@reduce_add(w)) { return 1 }
  >     if !math.is_nan(@reduce_mul(w)) { return 2 }
  >     const z = vec(f64, 4) { -0.0, 0.0, 1.0, 2.0 }
  >     if 1.0 / @reduce_max(z) < 0.0 { return 3 }
  >     const negzero = vec(f64, 4) { -0.0, -0.0, -0.0, -0.0 }
  >     if 1.0 / @reduce_add(negzero) > 0.0 { return 4 }
  >     const a = vec(i32, 8) { 1, 2, 3, 4, 5, 6, 7, 8 }
  >     if @reduce_add(a) != 36 { return 5 }
  >     if @reduce_mul(vec(i32, 4) { 2, 3, 4, 5 }) != 120 { return 6 }
  >     if @reduce_min(a) != 1 || @reduce_max(a) != 8 { return 7 }
  >     if @reduce_and(vec(u8, 4) { 15, 7, 3, 1 }) != 1 { return 8 }
  >     if @reduce_or(vec(u8, 4) { 1, 2, 4, 8 }) != 15 { return 9 }
  >     if @reduce_xor(vec(u8, 4) { 1, 2, 3, 4 }) != 4 { return 10 }
  >     const m = vec(bool, 4) { true, true, false, true }
  >     if @reduce_and(m) { return 11 }
  >     if !@reduce_or(m) { return 12 }
  >     if !@reduce_xor(m) { return 13 }
  >     const dot = @reduce_add(vec(f32, 4) { 1.0, 2.0, 3.0, 4.0 } * vec(f32, 4) { 5.0, 6.0, 7.0, 8.0 })
  >     if dot != 70.0 { return 14 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run reduce2.va; echo "exit=$?"
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
     --> reduce2.va:22:8
     |
  22 |     if dot != 70.0 { return 14 }
     |        ^^^^^^^^^^^
  exit=42
  $ cat > redover.va <<'EOF'
  > fn main(): i32 {
  >     const v = vec(i64, 4) { 9223372036854775807, 1, -1, 0 }
  >     if @reduce_add(v) != 9223372036854775807 { return 1 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run redover.va > out.txt 2>&1; echo "exit=$?"; head -1 out.txt
  exit=101
  thread 0 panicked: integer overflow at redover.va:3:8
  $ ../../src/main.exe run --mode release-safe redover.va > out.txt 2>&1; echo "exit=$?"; head -1 out.txt
  exit=101
  thread 0 panicked: integer overflow at redover.va:3:8
  $ ../../src/main.exe run --mode release-fast redover.va > out.txt 2>&1; echo "exit=$?"; head -1 out.txt
  exit=101
  thread 0 panicked: integer overflow at redover.va:3:8
  $ cat > badreduce.va <<'EOF'
  > fn main(): i32 {
  >     const m = vec(bool, 4) { true, false, true, false }
  >     _ = @reduce_add(m)
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check badreduce.va 2>&1 | head -1
  error[E0318]: @reduce_add takes a vector of numeric lanes, got vec(bool, 4)

A panicking vector load or reduction runs deferred cleanup, like a
panicking index.

  $ cat > vecdefer.va <<'EOF'
  > const fmt = @import("fmt")
  > fn load(xs: []const f32): f32 {
  >     defer { _ = fmt.println("deferred", []) }
  >     const v = @vec_load(vec(f32, 4), xs, 0)
  >     return v[0]
  > }
  > fn main(): i32 {
  >     const xs: [2]f32 = [1.0, 2.0]
  >     _ = load(xs[0..2])
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe run vecdefer.va > out.txt 2>&1; echo "exit=$?"; head -2 out.txt
  exit=101
  deferred
  thread 0 panicked: index out of bounds: vector offset 0 with 4 lanes exceeds slice length 2 at vecdefer.va:4:15
