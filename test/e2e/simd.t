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
  >     if !check64(fx.allocator()) { return 2 }
  >     if !check64(heap.page()) { return 3 }
  >     const ar0 = heap.arena(heap.page(), 128)
  >     if @is_error(ar0) { return 4 }
  >     var arena = ar0
  >     if !check64(arena.allocator()) { return 5 }
  >     var gpa = heap.gpa()
  >     if !check64(gpa.allocator()) { return 6 }
  >     var dbg = heap.debug(heap.page())
  >     if !check64(dbg.allocator()) { return 7 }
  >     var failing = testing.failing(heap.page(), 100)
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
  exit=42
  $ ../../src/main.exe run --mode release-fast loadstore.va; echo "exit=$?"
  exit=42
  $ cat > vecbounds.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > fn main(): void | io.IoError {
  >     const xs: [3]f32 = [1.0, 2.0, 3.0]
  >     const v = @vec_load(vec(f32, 4), xs[0..3], 0)
  >     fmt.println("{}", [v[0]])?
  >     return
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
  >     const v = @vec_load(vec(f32, 4), xs[0..4], off)
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe run --mode release-fast vecneg.va > out.txt 2>&1; echo "exit=$?"; head -1 out.txt
  exit=101
  thread 0 panicked: index out of bounds: vector offset -1 with 4 lanes exceeds slice length 4 at vecneg.va:4:15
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
  $ ../../src/main.exe run --mode release-fast redover.va; echo "exit=$?"
  exit=42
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

SIMD stage 3, part 1: internal ABI. Vectors up to 64 bytes pass and
return as first-class vector values; wider vectors take the
caller-copy path. Copy semantics hold at every size: a global
write, a later argument, or another pointer cannot change an
earlier parameter, and the same local passed twice gets two copies.

  $ cat > vecabi.va <<'EOF2'
  > const fmt = @import("fmt")
  > const thread = @import("thread")
  > type Wide = vec(i64, 16)
  > var g: vec(i64, 16) = @splat(vec(i64, 16), 1)
  > fn read_wide(x: vec(i64, 16)): i64 {
  >     unsafe { g[0] = 99 }
  >     return x[0]
  > }
  > fn read_mid(x: vec(i64, 8)): i64 { return x[0] }
  > fn mutate(p: *vec(i64, 16)): i64 {
  >     unsafe { (*p)[0] = 77 }
  >     return 0
  > }
  > fn pair(x: vec(i64, 16), y: i64): i64 { return x[0] + y }
  > fn both(x: vec(i64, 16), z: vec(i64, 16), p: *vec(i64, 16)): i64 {
  >     unsafe { (*p)[0] = 55 }
  >     return x[0] + z[0]
  > }
  > fn make_wide(v: i64): Wide { return @splat(Wide, v) }
  > fn id_alias(v: Wide): Wide { return v }
  > fn work(v: vec(f64, 16)): vec(f64, 16) {
  >     return v + @splat(vec(f64, 16), 1.0)
  > }
  > fn main(): void | error {
  >     fmt.println("global {}", [read_wide(unsafe { g })])?
  >     fmt.println("mid {}", [read_mid(@splat(vec(i64, 8), 5))])?
  >     var big = @splat(vec(i64, 16), 10)
  >     fmt.println("eval {}", [pair(big, mutate(&big))])?
  >     var big2 = @splat(vec(i64, 16), 3)
  >     fmt.println("both {}", [both(big2, big2, &big2)])?
  >     const made = make_wide(100)
  >     fmt.println("ret {}", [made[0] + made[15]])?
  >     const aliased = id_alias(@splat(Wide, 7))
  >     fmt.println("alias {}", [aliased[0]])?
  >     const f = fn(x: vec(i64, 16)): i64 { return x[1] }
  >     fmt.println("closure {}", [f(big)])?
  >     const base = @splat(vec(i64, 16), 20)
  >     const capture = fn(x: i64): i64 { return base[0] + x }
  >     fmt.println("capture {}", [capture(1)])?
  >     const h = thread.spawn(work, [@splat(vec(f64, 16), 2.0)])
  >     const r = h.join()
  >     if @is_error(r) {
  >         fmt.println("spawn error")?
  >     } else {
  >         fmt.println("spawn {}", [r[0] + r[15]])?
  >     }
  >     return
  > }
  > EOF2
  $ for mode in debug release-safe release-fast release-small; do ../../src/main.exe run --mode $mode vecabi.va; done
  global 1
  mid 5
  eval 10
  both 6
  ret 200
  alias 7
  closure 10
  capture 21
  spawn 6
  global 1
  mid 5
  eval 10
  both 6
  ret 200
  alias 7
  closure 10
  capture 21
  spawn 6
  global 1
  mid 5
  eval 10
  both 6
  ret 200
  alias 7
  closure 10
  capture 21
  spawn 6
  global 1
  mid 5
  eval 10
  both 6
  ret 200
  alias 7
  closure 10
  capture 21
  spawn 6
  $ cat > vecshape.va <<'EOF2'
  > fn id32(v: vec(f64, 4)): vec(f64, 4) { return v }
  > fn id64(v: vec(f64, 8)): vec(f64, 8) { return v }
  > fn id128(v: vec(f64, 16)): vec(f64, 16) { return v }
  > fn main(): i32 {
  >     const a = id32(@splat(vec(f64, 4), 1.5))
  >     const b = id64(@splat(vec(f64, 8), 2.5))
  >     const c = id128(@splat(vec(f64, 16), 3.5))
  >     if a[0] != 1.5 || b[7] != 2.5 || c[15] != 3.5 { return 1 }
  >     return 42
  > }
  > EOF2
  $ ../../src/main.exe dump --llvm vecshape.va | grep -E '^define .*@va\.id' | sed -E 's/ "probe-stack".*//'
  define <4 x double> @va.id32(<4 x double> %v0)
  define <8 x double> @va.id64(<8 x double> %v0)
  define void @va.id128(ptr noalias sret(<16 x double>) %sret, ptr noalias readonly %v0.ptr)

SIMD stage 3, part 2: vectors are not C types. A vector parameter,
return, or exported signature is rejected plainly, wherever the
vector hides, including a variadic argument. A pointer to the
lanes or an array crosses fine.

  $ cat > cext.va <<'EOF2'
  > extern "c" fn takes(v: vec(f32, 4)): void
  > extern "c" fn gives(): vec(f32, 4)
  > fn main(): i32 { return 0 }
  > EOF2
  $ ../../src/main.exe check cext.va 2>&1 | grep -c "cannot cross the C boundary"
  2
  $ ../../src/main.exe check cext.va 2>&1 | head -1
  error[E0300]: vec(f32, 4) cannot cross the C boundary. Pass a pointer to the lanes or an array instead
  $ cat > cexp.va <<'EOF2'
  > pub extern "c" fn f(v: vec(f32, 4)): vec(f32, 4) { return v }
  > fn main(): i32 { return 0 }
  > EOF2
  $ ../../src/main.exe check cexp.va 2>&1 | head -1
  error[E0300]: vec(f32, 4) cannot cross the C boundary. Pass a pointer to the lanes or an array instead
  $ cat > cnest.va <<'EOF2'
  > type V = vec(f32, 4)
  > extern "c" fn takes_alias(v: V): void
  > struct S { v: vec(f32, 4) }
  > extern "c" fn takes_struct(s: S): void
  > extern "c" fn takes_array(a: [2]vec(f32, 4)): void
  > extern "c" fn takes_callback(f: fn(v: vec(f32, 4)): void): void
  > fn main(): i32 { return 0 }
  > EOF2
  $ ../../src/main.exe check cnest.va 2>&1 | grep -c "cannot cross the C boundary"
  4
  $ cat > cvar.va <<'EOF2'
  > extern "c" fn logf(fmt: [*:0]u8, ...): i32
  > fn main(): i32 {
  >     const v = vec(f32, 4) { 1.0, 2.0, 3.0, 4.0 }
  >     return unsafe { logf("x", v) }
  > }
  > EOF2
  $ ../../src/main.exe check cvar.va 2>&1 | head -1
  error[E0300]: vec(f32, 4) cannot cross the C boundary. Pass a pointer to the lanes or an array instead
  $ cat > cok.va <<'EOF2'
  > extern "c" fn takes_ptr(p: *vec(f32, 4)): void
  > extern "c" fn takes_array(a: [4]f32): [4]f32
  > pub extern "c" fn exported(p: *vec(f32, 4)): i32 {
  >     _ = p
  >     return 42
  > }
  > fn main(): i32 { return 0 }
  > EOF2
  $ ../../src/main.exe check cok.va; echo "exit=$?"
  exit=0

SIMD stage 3, part 3: comptime vector evaluation. Literals, splat,
shuffle, masks, elementwise and saturating operations, select, and
reductions evaluate at compile time with the same pairwise tree
and overflow rules: a reduction node or lane that would panic at
runtime is a compile error. Loading from a slice is a runtime
operation and is not comptime evaluable.

  $ cat > veccomptime.va <<'EOF2'
  > comptime const V = vec(i32, 4) { 1, 2, 3, 4 } + @splat(vec(i32, 4), 10)
  > comptime const S = @reduce_add(V)
  > fn make(): vec(i32, 4) { return vec(i32, 4) { 1, 2, 3, 4 } }
  > fn main(): i32 {
  >     comptime const a = make()
  >     comptime const b = @splat(vec(i32, 4), 10)
  >     comptime const c = a + b
  >     comptime const d = c * a - b
  >     comptime const s = @shuffle(a, b, [0, 5, -1, 2])
  >     comptime const m = a < b
  >     comptime const picked = @select(m, a, b)
  >     if V[1] != 12 || S != 50 { return 1 }
  >     if c[0] != 11 || d[1] != 14 || s[1] != 10 || s[2] != 0 { return 2 }
  >     if !m[3] || picked[2] != 3 { return 3 }
  >     comptime const sat = vec(i8, 4) { 100, -100, 10, -10 } +| vec(i8, 4) { 100, -100, 5, -5 }
  >     if sat[0] != 127 || sat[1] != -128 || sat[2] != 15 { return 4 }
  >     comptime const mask = m && vec(bool, 4) { true, true, false, true }
  >     comptime const nmask = !mask
  >     if !mask[0] || mask[2] || nmask[0] || !nmask[2] { return 5 }
  >     comptime const tree = @reduce_add(vec(f64, 4) { 1e20, 1.0, -1e20, 1.0 })
  >     if tree != 0.0 { return 6 }
  >     comptime const mn = @reduce_min(vec(f64, 4) { 0.0, -0.0, 1.0, 2.0 })
  >     if 1.0 / mn > 0.0 { return 7 }
  >     comptime const nan = @reduce_max(vec(f64, 4) { 1.0, 0.0 / 0.0, 2.0, 3.0 })
  >     if nan == nan { return 8 }
  >     const v: vec(i32, 4) = comptime {
  >         var x = vec(i32, 4) { 1, 2, 3, 4 }
  >         x += @splat(vec(i32, 4), 10)
  >         x[1] = 99
  >         x -|= @splat(vec(i32, 4), 1)
  >         x
  >     }
  >     if v[0] != 10 || v[1] != 98 || v[3] != 13 { return 9 }
  >     return 42
  > }
  > EOF2
  $ ../../src/main.exe run veccomptime.va; echo "exit=$?"
  exit=42
  $ cat > vecctover.va <<'EOF2'
  > fn main(): i32 {
  >     comptime const s = @reduce_add(vec(i64, 4) { 9223372036854775807, 1, -1, 0 })
  >     return i32(s)
  > }
  > EOF2
  $ ../../src/main.exe check vecctover.va 2>&1 | head -1
  error[E0318]: comptime const `s` cannot be computed at compile time: integer overflow: 9223372036854775807 + 1 is too large to compute at compile time
  $ cat > veccti8.va <<'EOF2'
  > fn main(): i32 {
  >     comptime const a = vec(i8, 4) { 100, 0, 0, 0 }
  >     comptime const b = a + a
  >     return i32(b[0])
  > }
  > EOF2
  $ ../../src/main.exe check veccti8.va 2>&1 | head -1
  error[E0318]: comptime const `b` cannot be computed at compile time: integer overflow: value 200 does not fit in i8 at compile time
  $ cat > vecctload.va <<'EOF2'
  > fn main(): i32 {
  >     comptime const xs: [4]i32 = [1, 2, 3, 4]
  >     comptime const v = @vec_load(vec(i32, 4), xs[0..4], 0)
  >     return v[2]
  > }
  > EOF2
  $ ../../src/main.exe check vecctload.va 2>&1 | head -1
  error[E0318]: comptime const `v` must be known at compile time, but its initializer is not compile-time evaluable. Use literals, other comptime consts, @size_of/@align_of/@offset_of, or a plain `const` for a runtime value

SIMD stage 3, part 4: builtin.simd_bits and narrow-target
legalization. The fact is the widest native vector register in
bits for the target as configured (128 on x86_64 and aarch64, 0
where vectors scalarize), it prunes branches like other target
facts, and wide vectors compile, build, and run on wasm32 and
freestanding targets with unchanged size and alignment.

  $ cat > vecbits.va <<'EOF2'
  > const builtin = @import("builtin")
  > fn main(): i32 {
  >     if builtin.simd_bits >= 128 {
  >         return 42
  >     } else {
  >         return missing_scalar_fallback()
  >     }
  > }
  > EOF2
  $ ../../src/main.exe run vecbits.va; echo "exit=$?"
  exit=42
  $ cat > vecbits0.va <<'EOF2'
  > const builtin = @import("builtin")
  > fn main(): i32 {
  >     if builtin.simd_bits == 0 {
  >         return 42
  >     } else {
  >         return missing_wide_path()
  >     }
  > }
  > EOF2
  $ ../../src/main.exe check --target wasm32-wasi vecbits0.va; echo "exit=$?"
  exit=0
  $ ../../src/main.exe dump --builtin --target aarch64-linux | grep '^simd_bits:'
  simd_bits: 128
  $ ../../src/main.exe dump --builtin --target riscv64-linux | grep '^simd_bits:'
  simd_bits: 0
  $ cat > vecwide.va <<'EOF2'
  > fn f(v: vec(f64, 16)): vec(f64, 16) { return v + @splat(vec(f64, 16), 1.0) }
  > fn main(): i32 {
  >     const v = f(@splat(vec(f64, 16), 2.0))
  >     const w = @shuffle(v, v, [0, 1, 2, 3, 4, 5, 6, 7])
  >     if @reduce_add(w) != 24.0 { return 1 }
  >     if @size_of(vec(f64, 8)) != 64 || @align_of(vec(f64, 8)) != 64 { return 2 }
  >     if @size_of(vec(bool, 64)) != 8 || @align_of(vec(bool, 64)) != 1 { return 3 }
  >     return 42
  > }
  > EOF2
  $ for t in wasm32-wasi wasm32-freestanding x86_64-freestanding aarch64-linux riscv64-linux arm-linux x86-linux; do ../../src/main.exe check --target $t vecwide.va || echo "check $t failed"; done; echo checked
  checked
  $ ../../src/main.exe build --target wasm32-wasi vecwide.va -o vecwide.wasm && test -s vecwide.wasm && echo wasm-ok
  wasm-ok
  $ ../../src/main.exe build --target wasm32-freestanding vecwide.va -o vecwide_fs.wasm && test -s vecwide_fs.wasm && echo wasm-fs-ok
  wasm-fs-ok
  $ ../../src/main.exe build --target x86_64-freestanding vecwide.va -o vecwide_fs && ./vecwide_fs; echo "exit=$?"
  exit=42
