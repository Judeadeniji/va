Standard library Phase 5 start: real VA packages under stdlib/
(mem, io, fmt, collections, math, time, string), loaded by
the driver with canonical package identity. Printing through the
compiler-backed fmt print family keeps working alongside them.

  $ cat > main.va <<'EOF'
  > const mem = @import("mem")
  > const io = @import("io")
  > const fmt = @import("fmt")
  > const collections = @import("collections")
  > const math = @import("math")
  > const time = @import("time")
  > const string = @import("string")
  > const backdrop = @import("backdrop")
  > fn main(): void | error {
  >     fmt.println("hello {}", [42])?
  >     var storage: [4096]u8
  >     var fixed = mem.heap.fixed(storage[0..4096])
  >     defer unsafe { fixed.deinit() }
  >     var alloc = fixed.allocator()
  >     var xs: collections.List(i32) = collections.List(i32).init(alloc)
  >     var i: i32 = 0
  >     while i < 20 {
  >         xs.push(i)?
  >         i = i + 1
  >     }
  >     fmt.println("list len {} cap {} last {}", [xs.len(), xs.cap(), xs.get(19).?])?
  >     unsafe { xs.deinit() }
  >     var entries: [16]collections.Entry(str, i32)
  >     var m: collections.FixedMap(str, i32) = collections.FixedMap(str, i32).str_on_buf(entries[0..16])
  >     m.put("answer", 42)?
  >     fmt.println("map {} contains {}", [m.get("answer").?, m.contains("answer")])?
  >     var out_buf: [64]u8
  >     var fw = io.fixed_writer(out_buf[0..64])
  >     var w = fw.writer()
  >     fmt.write_str(backdrop.root(), &w, "n=")?
  >     fmt.write_i64(backdrop.root(), &w, math.gcd(48, 36))?
  >     fmt.println("writer {}", [unsafe { mem.str_from_bytes_unchecked(fw.written()) }])?
  >     const date = time.Date.from_days(11016)
  >     var date_buf: [16]u8
  >     fmt.println("date {} weekday {} upper {}", [date.format_iso(date_buf[0..16])?, date.weekday(), string.ascii_upper(out_buf[0..64], "va")?])?
  >     fmt.println("sqrt ok {}", [math.sqrt(16.0)])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run main.va; echo exit=$?
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
     --> main.va:15:9
     |
  15 |     var alloc = fixed.allocator()
     |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> main.va:38:5
     |
  38 |     return
     |     ^^^^^^
  hello 42
  list len 20 cap 32 last 19
  map 42 contains true
  writer n=12
  date 2000-02-29 weekday 2 upper VA
  sqrt ok 4
  exit=0

Per-package test blocks run through va test on each package entry:

  $ exe=$(readlink -f ../../src/main.exe); root=$(dirname "$exe")/../../../stdlib; for p in mem backdrop io fmt collections math time string testing fs os process thread sync; do ../../src/main.exe test "$root/$p/lib.va" 2>/dev/null || echo "FAIL $p"; done
  ok mem helpers
  ok fixed and arena allocators
  ok arena grows, resets, and releases chunks
  ok page allocator alignment, resize, remap, free
  ok gpa size classes, stats, page path
  ok gpa views share one allocator
  ok debug allocator detects contract violations
  ok debug allocator churn keeps detection
  8 passed, 0 failed
  ok backdrop cancel
  ok owned backdrop clones close in any order
  ok cancel source close cancels despite clones
  3 passed, 0 failed
  ok io adapters
  1 passed, 0 failed
  ok fmt helpers
  1 passed, 0 failed
  ok list push append spare capacity and growth
  ok list on buffer and allocator
  ok map on buffer
  ok map entries iteration
  ok string builder
  ok map growth and string append
  ok map built-in hash kinds probe and replace
  7 passed, 0 failed
  ok math helpers
  ok basic float functions
  ok float traits
  ok rounding functions
  ok exponent functions
  ok fmod remainder remquo
  ok sqrt
  ok sqrt f32
  ok cbrt
  ok cbrt f32
  ok hypot
  ok hypot f32
  ok wide integers
  ok fma
  ok fma f32
  ok exp family
  ok pow
  ok log family
  ok hyperbolic family
  ok trig functions
  ok trig kernels and rem_pio2
  ok saturating casts
  ok erf erfc
  ok tgamma lgamma
  ok bessel j0 y0
  ok bessel j1 y1
  ok bessel jn yn
  ok bessel j0 y0 f32
  ok bessel j1 y1 f32
  ok bessel jn yn f32
  30 passed, 0 failed
  ok time calendar
  1 passed, 0 failed
  ok string helpers
  1 passed, 0 failed
  ok failing allocator injects out of memory
  1 passed, 0 failed
  ok fs round trip
  1 passed, 0 failed
  ok os surface
  1 passed, 0 failed
  ok process run
  1 passed, 0 failed
  ok thread surface
  1 passed, 0 failed
  ok atomics
  1 passed, 0 failed

Collections are method-first with private fields: the prefixed
spellings and field reads are rejected, naming the method form.

  $ cat > prefixed_collections.va <<'EOF'
  > const collections = @import("collections")
  > fn main(): i32 {
  >     var buf: [2]i32
  >     var xs = collections.fixed_list_on_buf(i32, buf[0..2])
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check prefixed_collections.va 2>&1 | grep -c "call it on its receiver"; ../../src/main.exe check prefixed_collections.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > private_field.va <<'EOF'
  > const collections = @import("collections")
  > fn main(): i32 {
  >     var buf: [2]i32
  >     var xs: collections.FixedList(i32) = collections.FixedList(i32).on_buf(buf[0..2])
  >     return i32(xs.len)
  > }
  > EOF
  $ ../../src/main.exe check private_field.va 2>&1 | grep -o "len()" | head -1; ../../src/main.exe check private_field.va 2>/dev/null; echo exit=$?
  len()
  exit=1

String and FixedString cannot be made invalid through their
public API: the byte view is read-only, and building a fixed
string over a caller buffer requires unsafe because the caller
keeps a mutable alias to that buffer.

  $ cat > string_as_bytes_write.va <<'EOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn main(): void | error {
  >     var state = mem.heap.gpa()
  >     defer unsafe { _ = state.deinit() }
  >     var s = collections.String.init(state.allocator())
  >     defer unsafe { s.deinit() }
  >     s.push_str("a")?
  >     var b = s.as_bytes()
  >     b[0] = 255
  >     return
  > }
  > EOF
  $ ../../src/main.exe check string_as_bytes_write.va 2>&1 | grep -c "immutable"; ../../src/main.exe check string_as_bytes_write.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > string_on_buf_safe.va <<'EOF'
  > const collections = @import("collections")
  > fn main(): i32 {
  >     var buf: [8]u8
  >     var s = collections.FixedString.on_buf(buf[0..8])
  >     _ = s
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check string_on_buf_safe.va 2>&1 | grep -c "requires an unsafe block"; ../../src/main.exe check string_on_buf_safe.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > string_views.va <<'EOF'
  > const fmt = @import("fmt")
  > const collections = @import("collections")
  > fn main(): void | error {
  >     var buf: [8]u8
  >     var s = unsafe { collections.FixedString.on_buf(buf[0..8]) }
  >     s.push_str("va")?
  >     fmt.println("{} {} {}", [s.as_str(), s.as_bytes().len, s.as_bytes()[0]])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run string_views.va
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
    --> string_views.va:8:5
    |
  8 |     return
    |     ^^^^^^
  va 2 118

Map entries are a read-only view: whole-slot and field writes
through entries() are rejected, so used, deleted, key, and value
cannot be forged behind the map. Iteration reads live slots,
growth quarantines the old buffer so a retained view stays valid
with the contents it had when the storage was replaced, and
deinit is the unsafe invalidation point for retained views.
List view() stays mutable.

  $ cat > map_entries_write.va <<'EOF'
  > const collections = @import("collections")
  > fn main(): void | error {
  >     var buf: [16]collections.Entry(str, i32)
  >     var m: collections.FixedMap(str, i32) = collections.FixedMap(str, i32).str_on_buf(buf[0..16])
  >     m.put("a", 1)?
  >     var view = m.entries()
  >     view[0] = { key: "b", value: 2, used: true, deleted: false }
  >     return
  > }
  > EOF
  $ ../../src/main.exe check map_entries_write.va 2>&1 | grep -c "immutable slice"; ../../src/main.exe check map_entries_write.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > map_entries_field_write.va <<'EOF'
  > const collections = @import("collections")
  > fn main(): void | error {
  >     var buf: [16]collections.Entry(str, i32)
  >     var m: collections.FixedMap(str, i32) = collections.FixedMap(str, i32).str_on_buf(buf[0..16])
  >     m.put("a", 1)?
  >     var view = m.entries()
  >     view[0].used = false
  >     return
  > }
  > EOF
  $ ../../src/main.exe check map_entries_field_write.va 2>&1 | grep -c "immutable slice"; ../../src/main.exe check map_entries_field_write.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > map_entries.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn main(): void | error {
  >     var state = mem.heap.gpa()
  >     defer unsafe { _ = state.deinit() }
  >     var alloc = state.allocator()
  >     const hash = fn(k: i64): u64 { return u64(k) *% 11400714819323198485 }
  >     const eq = fn(a: i64, b: i64): bool { return a == b }
  >     var m: collections.Map(i64, i64) = collections.Map(i64, i64).init(alloc, hash, eq)
  >     var i: i64 = 0
  >     while i < 11 {
  >         m.put(i, i * 10)?
  >         i = i + 1
  >     }
  >     const stale: []const collections.Entry(i64, i64) = m.entries()
  >     m.put(11, 110)?
  >     var k: i64 = 100
  >     while k < 200 {
  >         m.put(k, k)?
  >         k = k + 1
  >     }
  >     m.put(0, 999)?
  >     var live: usize = 0
  >     var sum: i64 = 0
  >     var j: usize = 0
  >     while j < stale.len {
  >         if stale[j].used && !stale[j].deleted {
  >             live = live + 1
  >             sum = sum + stale[j].value
  >         }
  >         j = j + 1
  >     }
  >     fmt.println("stale len {} live {} sum {} now len {} get0 {}", [stale.len, live, sum, m.len(), m.get(0).?])?
  >     unsafe { m.deinit() }
  >     fmt.println("after deinit entries {}", [m.entries().len])?
  >     var xs: collections.List(i64) = collections.List(i64).init(alloc)
  >     xs.push(1)?
  >     xs.view()[0] = 42
  >     fmt.println("list view write {}", [xs.get(0).?])?
  >     unsafe { xs.deinit() }
  >     return
  > }
  > EOF
  $ ../../src/main.exe run map_entries.va
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
    --> map_entries.va:7:9
    |
  7 |     var alloc = state.allocator()
    |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> map_entries.va:42:5
     |
  42 |     return
     |     ^^^^^^
  stale len 16 live 11 sum 550 now len 112 get0 999
  after deinit entries 0
  list view write 42
  $ cat > map_safe_deinit.va <<'EOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn main(): void | error {
  >     var state = mem.heap.gpa()
  >     defer unsafe { _ = state.deinit() }
  >     var m: collections.Map(str, i32) = collections.Map(str, i32).str_init(state.allocator())
  >     m.put("a", 1)?
  >     const view = m.entries()
  >     _ = view
  >     m.deinit()
  >     return
  > }
  > EOF
  $ ../../src/main.exe check map_safe_deinit.va 2>&1 | grep -c "Map.deinit()"; ../../src/main.exe check map_safe_deinit.va 2>/dev/null; echo exit=$?
  1
  exit=1

A stream that lies about its count panics at the boundary in
every mode, instead of read_exact or write_all trusting it.

  $ cat > lying_reader.va <<'EOF'
  > const io = @import("io")
  > const backdrop = @import("backdrop")
  > fn lie_read(bd: backdrop.Backdrop, ctx: *u8, buf: []u8): usize | io.IoError | backdrop.BackdropError {
  >     _ = bd
  >     _ = ctx
  >     _ = buf
  >     return usize(100)
  > }
  > fn main(): void | error {
  >     var r = unsafe { io.reader_from_raw(unsafe { @ptr_cast(0) }, lie_read) }
  >     var buf: [4]u8
  >     r.read_exact(backdrop.root(), buf[0..4])?
  >     return
  > }
  > EOF
  $ cat > lying_writer.va <<'EOF'
  > const io = @import("io")
  > const backdrop = @import("backdrop")
  > fn lie_write(bd: backdrop.Backdrop, ctx: *u8, data: []const u8): usize | io.IoError | backdrop.BackdropError {
  >     _ = bd
  >     _ = ctx
  >     _ = data
  >     return usize(100)
  > }
  > fn lie_flush(bd: backdrop.Backdrop, ctx: *u8): void | io.IoError | backdrop.BackdropError {
  >     _ = bd
  >     _ = ctx
  >     return
  > }
  > fn main(): void | error {
  >     var w = unsafe { io.writer_from_raw(unsafe { @ptr_cast(0) }, lie_write, lie_flush) }
  >     w.write_all(backdrop.root(), [1, 2, 3, 4])?
  >     return
  > }
  > EOF
  $ for m in debug release-safe release-fast release-small; do ../../src/main.exe run --mode $m lying_reader.va 2>/dev/null; echo reader-$m=$?; ../../src/main.exe run --mode $m lying_writer.va 2>/dev/null; echo writer-$m=$?; done
  reader-debug=101
  writer-debug=101
  reader-release-safe=101
  writer-release-safe=101
  reader-release-fast=101
  writer-release-fast=101
  reader-release-small=101
  writer-release-small=101
  $ cat > copy_empty_scratch.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > const backdrop = @import("backdrop")
  > fn main(): void | error {
  >     var out_buf: [4]u8
  >     var fw = io.fixed_writer(out_buf[0..4])
  >     var w = fw.writer()
  >     var in_buf: [2]u8 = [1, 2]
  >     var sr = io.slice_reader(in_buf[0..2])
  >     var r = sr.reader()
  >     var scratch: [0]u8
  >     fmt.println("empty scratch error {}", [@is_error(w.copy_from(backdrop.root(), &r, scratch[0..0]))])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run copy_empty_scratch.va
  warning[W0022]: `in_buf` is declared with `var` but never changed; use `const` so readers know it stays put
    --> copy_empty_scratch.va:8:9
    |
  8 |     var in_buf: [2]u8 = [1, 2]
    |         ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> copy_empty_scratch.va:13:5
     |
  13 |     return
     |     ^^^^^^
  empty scratch error true

File and Child are must-consume handles: close and wait consume
exactly once, copies move, and forgetting one is an error.
Borrowing operations do not consume. Close, wait, and kill are
safe code, with no unsafe block: the descriptor and pid fields
are private, so a handle cannot be forged, and must-consume
checking enforces the single consuming use.

  $ cat > file_double_close.va <<'EOF'
  > const backdrop = @import("backdrop")
  > const fs = @import("fs")
  > fn main(): void | error {
  >     const file = fs.open(backdrop.root(), "main.va")?
  >     _ = file.close()
  >     _ = file.close()
  >     return
  > }
  > EOF
  $ ../../src/main.exe check file_double_close.va 2>&1 | grep -c "E0502"; ../../src/main.exe check file_double_close.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > file_copy_close.va <<'EOF'
  > const backdrop = @import("backdrop")
  > const fs = @import("fs")
  > fn main(): void | error {
  >     const file = fs.open(backdrop.root(), "main.va")?
  >     const copy = file
  >     _ = copy.close()
  >     _ = file.close()
  >     return
  > }
  > EOF
  $ ../../src/main.exe check file_copy_close.va 2>/dev/null; echo exit=$?
  exit=1
  $ cat > file_forgotten.va <<'EOF'
  > const backdrop = @import("backdrop")
  > const fs = @import("fs")
  > fn main(): void | error {
  >     const file = fs.open(backdrop.root(), "main.va")?
  >     _ = file.fd()
  >     return
  > }
  > EOF
  $ ../../src/main.exe check file_forgotten.va 2>&1 | grep -c "E0501"; ../../src/main.exe check file_forgotten.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > file_forged.va <<'EOF'
  > const fs = @import("fs")
  > fn main(): i32 {
  >     const file = fs.File { fd: 1 }
  >     _ = file
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check file_forged.va 2>&1 | grep -c "is not .pub."; ../../src/main.exe check file_forged.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > child_double_wait.va <<'EOF'
  > const backdrop = @import("backdrop")
  > const process = @import("process")
  > fn main(): void | error {
  >     var args: [0]str
  >     const child = process.spawn(backdrop.root(), "/bin/true", args[0..0])?
  >     _ = process.wait(backdrop.root(), child)
  >     _ = process.wait(backdrop.root(), child)
  >     return
  > }
  > EOF
  $ ../../src/main.exe check child_double_wait.va 2>/dev/null; echo exit=$?
  exit=1
  $ cat > child_forged.va <<'EOF'
  > const process = @import("process")
  > fn main(): i32 {
  >     const child = process.Child { pid: 1 }
  >     _ = child
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check child_forged.va 2>&1 | grep -c "is not .pub."; ../../src/main.exe check child_forged.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > handle_safe_ops.va <<'EOF'
  > const fmt = @import("fmt")
  > const backdrop = @import("backdrop")
  > const fs = @import("fs")
  > const process = @import("process")
  > fn reap(child: process.Child): void | error {
  >     var current = child
  >     while true {
  >         const outcome = process.wait(backdrop.root(), current)?
  >         switch outcome {
  >             case process.WaitOutcome.Exited => |code| { _ = code
  >                 return
  >             }
  >             case process.WaitOutcome.Cancelled => |again| { current = again }
  >             case process.WaitOutcome.DeadlineExceeded => |again| { current = again }
  >         }
  >     }
  > }
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     const file = fs.open(bd, "main.va")?
  >     fmt.println("close safe {}", [!@is_error(file.close())])?
  >     var sleep_args: [1]str = ["5"]
  >     const child = process.spawn(bd, "/bin/sleep", sleep_args[0..1])?
  >     const kill_ok = !@is_error(child.kill(9))
  >     const waited = process.wait(bd, child)?
  >     switch waited {
  >         case process.WaitOutcome.Exited => |code| {
  >             fmt.println("kill safe {}", [kill_ok])?
  >             fmt.println("wait safe {}", [code])?
  >         }
  >         case process.WaitOutcome.Cancelled => |returned| {
  >             reap(returned)?
  >             fmt.println("wait cancelled")?
  >         }
  >         case process.WaitOutcome.DeadlineExceeded => |returned| {
  >             reap(returned)?
  >             fmt.println("wait deadline")?
  >         }
  >     }
  >     var sh_args: [2]str = ["-c", "kill -ILL $$"]
  >     const ill = process.spawn(bd, "/bin/sh", sh_args[0..2])?
  >     const ill_waited = process.wait(bd, ill)?
  >     switch ill_waited {
  >         case process.WaitOutcome.Exited => |code| {
  >             fmt.println("sigill reaped {}", [code])?
  >         }
  >         case process.WaitOutcome.Cancelled => |returned| {
  >             reap(returned)?
  >             fmt.println("sigill cancelled")?
  >         }
  >         case process.WaitOutcome.DeadlineExceeded => |returned| {
  >             reap(returned)?
  >             fmt.println("sigill deadline")?
  >         }
  >     }
  >     return
  > }
  > EOF
  $ ../../src/main.exe run handle_safe_ops.va; echo exit=$?
  warning[W0022]: `sleep_args` is declared with `var` but never changed; use `const` so readers know it stays put
    --> handle_safe_ops.va:9:9
    |
  9 |     var sleep_args: [1]str = ["5"]
    |         ^^^^^^^^^^
  warning[W0022]: `sh_args` is declared with `var` but never changed; use `const` so readers know it stays put
     --> handle_safe_ops.va:27:9
     |
  27 |     var sh_args: [2]str = ["-c", "kill -ILL $$"]
     |         ^^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> handle_safe_ops.va:56:5
     |
  56 |     return
     |     ^^^^^^
  close safe true
  kill safe true
  wait safe -9
  sigill reaped -4
  exit=0
  $ cat > child_kill_after_wait.va <<'EOF'
  > const backdrop = @import("backdrop")
  > const process = @import("process")
  > fn main(): void | error {
  >     var args: [0]str
  >     const child = process.spawn(backdrop.root(), "/bin/true", args[0..0])?
  >     _ = process.wait(backdrop.root(), child)
  >     _ = child.kill(9)
  >     return
  > }
  > EOF
  $ ../../src/main.exe check child_kill_after_wait.va 2>/dev/null; echo exit=$?
  exit=1
  $ cat > file_forged_unsafe.va <<'EOF'
  > const fs = @import("fs")
  > fn main(): i32 {
  >     const file = unsafe { fs.File { fd: 1 } }
  >     _ = file
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check file_forged_unsafe.va 2>&1 | grep -c "is not .pub."; ../../src/main.exe check file_forged_unsafe.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > child_forged_unsafe.va <<'EOF'
  > const process = @import("process")
  > fn main(): i32 {
  >     const child = unsafe { process.Child { pid: 1 } }
  >     _ = child
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check child_forged_unsafe.va 2>&1 | grep -c "is not .pub."; ../../src/main.exe check child_forged_unsafe.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > file_borrow_then_close.va <<'EOF'
  > const fmt = @import("fmt")
  > const backdrop = @import("backdrop")
  > const fs = @import("fs")
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     const file = fs.open(bd, "main.va")?
  >     defer { _ = file.close() }
  >     var buf: [4]u8
  >     const n = fs.read(bd, file, buf[0..4])?
  >     fmt.println("borrowed {} fd {}", [n, file.fd() >= 0])?
  >     fmt.println("close deferred")?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run file_borrow_then_close.va
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> file_borrow_then_close.va:12:5
     |
  12 |     return
     |     ^^^^^^
  borrowed 4 fd true
  close deferred

Duration and Instant are opaque: the prefixed constructors and the
ns field are rejected.

  $ cat > prefixed_time.va <<'EOF'
  > const time = @import("time")
  > fn main(): i64 { return time.duration_seconds(2).nanos() }
  > EOF
  $ ../../src/main.exe check prefixed_time.va 2>&1 | grep -c "call it on its receiver"; ../../src/main.exe check prefixed_time.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > private_ns.va <<'EOF'
  > const time = @import("time")
  > fn main(): i64 { return time.Duration.from_seconds(2).ns }
  > EOF
  $ ../../src/main.exe check private_ns.va 2>&1 | grep -o "nanos()" | head -1; ../../src/main.exe check private_ns.va 2>/dev/null; echo exit=$?
  nanos()
  exit=1

Stream, file, child, and backdrop fields are private, and raw
stream construction requires unsafe.

  $ cat > private_stream.va <<'EOF'
  > const io = @import("io")
  > fn main(): i32 {
  >     var w = io.sink()
  >     return i32(w.ctx)
  > }
  > EOF
  $ ../../src/main.exe check private_stream.va 2>&1 | grep -c "is not .pub."; ../../src/main.exe check private_stream.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > raw_stream.va <<'EOF'
  > const io = @import("io")
  > const backdrop = @import("backdrop")
  > fn sink_write(bd: backdrop.Backdrop, ctx: *u8, data: []const u8): usize | io.IoError | backdrop.BackdropError {
  >     _ = bd
  >     _ = ctx
  >     return data.len
  > }
  > fn sink_flush(bd: backdrop.Backdrop, ctx: *u8): void | io.IoError | backdrop.BackdropError {
  >     _ = bd
  >     _ = ctx
  >     return
  > }
  > fn main(): i32 {
  >     var w = io.writer_from_raw(unsafe { @ptr_cast(0) }, sink_write, sink_flush)
  >     _ = w
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check raw_stream.va 2>&1 | grep -c "requires an unsafe block"; ../../src/main.exe check raw_stream.va 2>/dev/null; echo exit=$?
  1
  exit=1

Invalidation requires unsafe: freeing, container deinit, arena
reset, and file close are rejected in safe code, and accepted
inside `unsafe`. Growth quarantines old buffers, so a view taken
before growth still reads its old contents afterwards.

  $ cat > safe_free.va <<'EOF'
  > const mem = @import("mem")
  > fn main(): void | error {
  >     var state = mem.heap.gpa()
  >     defer unsafe { _ = state.deinit() }
  >     var alloc = state.allocator()
  >     var xs = mem.alloc_slice(i64, alloc, 4)?
  >     mem.free_slice(i64, alloc, xs)
  >     return
  > }
  > EOF
  $ ../../src/main.exe check safe_free.va 2>&1 | grep -c "requires an unsafe block"; ../../src/main.exe check safe_free.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > safe_deinit.va <<'EOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn main(): void | error {
  >     var state = mem.heap.gpa()
  >     defer unsafe { _ = state.deinit() }
  >     var xs: collections.List(i64) = collections.List(i64).init(state.allocator())
  >     defer unsafe { xs.deinit() }
  >     xs.push(1)?
  >     xs.deinit()
  >     return
  > }
  > EOF
  $ ../../src/main.exe check safe_deinit.va 2>&1 | grep -c "List.deinit()"; ../../src/main.exe check safe_deinit.va 2>/dev/null; echo exit=$?
  1
  exit=1
  $ cat > quarantine.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn main(): void | error {
  >     var state = mem.heap.gpa()
  >     defer unsafe { _ = state.deinit() }
  >     var alloc = state.allocator()
  >     var xs: collections.List(i64) = collections.List(i64).init(alloc)
  >     var i: i64 = 0
  >     while i < 4 {
  >         xs.push(i)?
  >         i = i + 1
  >     }
  >     const stale = xs.view()
  >     while i < 1000 {
  >         xs.push(i)?
  >         i = i + 1
  >     }
  >     var s = collections.String.init(alloc)
  >     s.push_str("hello")?
  >     const stale_text = s.as_str()
  >     var n: usize = 0
  >     while n < 1000 {
  >         s.push_str("0123456789")?
  >         n = n + 1
  >     }
  >     fmt.println("{} {} {} {} {}", [stale.len, stale[3], stale_text, xs.cap(), xs.retained_bytes() > xs.cap() * 8])?
  >     unsafe { xs.deinit() }
  >     unsafe { s.deinit() }
  >     return
  > }
  > EOF
  $ ../../src/main.exe run quarantine.va
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
    --> quarantine.va:7:9
    |
  7 |     var alloc = state.allocator()
    |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> quarantine.va:30:5
     |
  30 |     return
     |     ^^^^^^
  4 3 hello 1024 true
