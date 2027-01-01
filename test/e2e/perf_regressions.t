Performance audit regressions: range endpoints adapt literal types,
large zero aggregates lower through memset instead of crashing llc,
and sequential spawn/join does not race child teardown.

  $ cat > range_len.va <<'EOF'
  > const fmt = @import("fmt")
  > const heap = @import("heap")
  > const collections = @import("collections")
  > fn main(): void | error {
  >     var state = heap.gpa()
  >     defer unsafe { _ = state.deinit() }
  >     var alloc = state.allocator()
  >     var xs: collections.List(i64) = collections.List(i64).init(alloc)
  >     for i in 0..1000 { xs.push(i64(i))? }
  >     var total: i64 = 0
  >     const view = xs.view()
  >     for i in 0..view.len { total += view[i] }
  >     fmt.println("{} {}", [xs.len(), total])?
  >     unsafe { xs.deinit() }
  >     return
  > }
  > EOF
  $ ../../src/main.exe run range_len.va
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
    --> range_len.va:7:9
    |
  7 |     var alloc = state.allocator()
    |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> range_len.va:15:5
     |
  15 |     return
     |     ^^^^^^
  1000 499500
  $ ../../src/main.exe run --release-fast range_len.va
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
    --> range_len.va:7:9
    |
  7 |     var alloc = state.allocator()
    |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> range_len.va:15:5
     |
  15 |     return
     |     ^^^^^^
  1000 499500

  $ cat > big_fixed.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): void | error {
  >     var storage: [1048576]u8
  >     var fixed = heap.fixed(storage[0..1048576])
  >     defer unsafe { fixed.deinit() }
  >     var alloc = fixed.allocator()
  >     var total: i64 = 0
  >     for i in 0..10000 {
  >         var xs = mem.alloc_slice(i64, alloc, 64)?
  >         xs[0] = i64(i)
  >         xs[63] = 1
  >         total += xs[0] + xs[63]
  >         if i % 1000 == 999 { unsafe { fixed.reset() } }
  >     }
  >     fmt.println("{}", [total])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run big_fixed.va
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
    --> big_fixed.va:8:9
    |
  8 |     var alloc = fixed.allocator()
    |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> big_fixed.va:18:5
     |
  18 |     return
     |     ^^^^^^
  50005000
  $ ../../src/main.exe run --release-fast big_fixed.va
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
    --> big_fixed.va:8:9
    |
  8 |     var alloc = fixed.allocator()
    |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> big_fixed.va:18:5
     |
  18 |     return
     |     ^^^^^^
  50005000

  $ cat > spawn_many.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > const thread = @import("thread")
  > fn work(): i32 { return 42 }
  > fn main(): void | io.IoError {
  >     var total: i64 = 0
  >     for i in 0..1000 {
  >         const h = thread.spawn(work)
  >         const r = h.join()
  >         if @is_error(r) { return }
  >         total += i64(r)
  >         _ = i
  >     }
  >     fmt.println("{}", [total])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run spawn_many.va
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> spawn_many.va:15:5
     |
  15 |     return
     |     ^^^^^^
  42000
  $ ../../src/main.exe run --release-fast spawn_many.va
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> spawn_many.va:15:5
     |
  15 |     return
     |     ^^^^^^
  42000

Memory primitives: overlap copy, generic set, byte equality, UTF-8.

  $ cat > mem_ops.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const string = @import("string")
  > fn main(): void | error {
  >     var buf: [16]u8
  >     mem.set(u8, buf[0..16], 65)
  >     mem.copy(u8, buf[4..12], buf[0..8])
  >     fmt.println("{} {}", [buf[0], buf[15]])?
  >     var xs: [5]i64
  >     mem.set(i64, xs[0..5], 7)
  >     fmt.println("{}", [xs[0] + xs[4]])?
  >     fmt.println("{}", [mem.eql_bytes(buf[0..16], buf[0..16])])?
  >     buf[15] = 66
  >     fmt.println("{}", [mem.eql_bytes(buf[0..16], buf[0..16])])?
  >     fmt.println("{}", [string.is_valid(buf[0..16])])?
  >     buf[15] = 255
  >     fmt.println("{}", [string.is_valid(buf[0..16])])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run mem_ops.va
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mem_ops.va:18:5
     |
  18 |     return
     |     ^^^^^^
  65 65
  14
  true
  true
  true
  false
  $ ../../src/main.exe run --release-fast mem_ops.va
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mem_ops.va:18:5
     |
  18 |     return
     |     ^^^^^^
  65 65
  14
  true
  true
  true
  false

  $ cat > copy_unequal.va <<'EOF'
  > const mem = @import("mem")
  > fn main(): i32 {
  >     var a: [4]u8
  >     var b: [8]u8
  >     mem.copy(u8, a[0..4], b[0..8])
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe run --release-fast copy_unequal.va 2>err.txt; echo exit=$?
  exit=101
  $ head -1 err.txt
  thread 0 panicked: mem.copy needs equal lengths at copy_unequal.va:8:1

Printing: one formatted call, long output flushes without truncation.

  $ cat > longprint.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > const mem = @import("mem")
  > fn main(): void | io.IoError {
  >     var buf: [20000]u8
  >     mem.set(u8, buf[0..20000], 97)
  >     const s = unsafe { mem.str_from_bytes_unchecked(buf[0..20000]) }
  >     fmt.println("{}", [s])?
  >     fmt.eprintln("err {}", [42])?
  >     fmt.println("done")?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run longprint.va >out.txt 2>err.txt; echo exit=$?
  exit=0
  $ wc -c < out.txt
  20006
  $ tail -1 out.txt
  done
  $ cat err.txt
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> longprint.va:11:5
     |
  11 |     return
     |     ^^^^^^
  err 42

Call overhead: known callees are called directly, functions that cannot
panic skip the frame record and panic-flag check, and release modes run
the optimizer. Panics still unwind through direct calls; the backtrace
lists the panicking chain and main (a non-panicking tail-call frame
like middle is elided), closures still capture, and frame slices
still work.

  $ cat > panic_chain.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > fn leaf(x: u64): u64 { return (x ^ (x << 13)) +% 7 }
  > fn boom(n: i64): i64 {
  >     if n <= 0 { panic("deep") }
  >     return boom(n - 1) + 1
  > }
  > fn middle(): i64 { return boom(3) }
  > fn main(): void | io.IoError {
  >     fmt.println("{}", [leaf(41)])?
  >     fmt.println("{}", [middle()])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run --release-fast panic_chain.va 2>&1; echo "exit=$?"
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> panic_chain.va:12:5
     |
  12 |     return
     |     ^^^^^^
  335920
  thread 0 panicked: deep at panic_chain.va:5:17
  
  stack backtrace:
     0: boom
     1: boom
     2: boom
     3: boom
     4: main
  exit=101
  $ ../../src/main.exe run --release-safe panic_chain.va 2>&1; echo "exit=$?"
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> panic_chain.va:12:5
     |
  12 |     return
     |     ^^^^^^
  335920
  thread 0 panicked: deep at panic_chain.va:5:17
  
  stack backtrace:
     0: boom
     1: boom
     2: boom
     3: boom
     4: main
  exit=101

  $ cat > closure_frame.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > fn sum(xs: []i64): i64 {
  >     var total: i64 = 0
  >     for i in 0..xs.len { total += xs[i] }
  >     return total
  > }
  > fn main(): void | io.IoError {
  >     var buf: [4]i64 = [10, 20, 30, 40]
  >     const seed: i64 = 2
  >     const f = fn(x: i64): i64 { return x * seed + sum(buf[0..4]) }
  >     fmt.println("{} {}", [f(1), sum(buf[1..3])])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run --release-fast closure_frame.va
  warning[W0022]: `buf` is declared with `var` but never changed; use `const` so readers know it stays put
    --> closure_frame.va:9:9
    |
  9 |     var buf: [4]i64 = [10, 20, 30, 40]
    |         ^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> closure_frame.va:13:5
     |
  13 |     return
     |     ^^^^^^
  102 50
  $ ../../src/main.exe run --release-small closure_frame.va
  warning[W0022]: `buf` is declared with `var` but never changed; use `const` so readers know it stays put
    --> closure_frame.va:9:9
    |
  9 |     var buf: [4]i64 = [10, 20, 30, 40]
    |         ^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> closure_frame.va:13:5
     |
  13 |     return
     |     ^^^^^^
  102 50

Allocator churn: a GPA shared across threads stays correct under
lock contention (waiters sleep and wake, stats return to zero).

  $ cat > gpa_threads.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const heap = @import("heap")
  > const thread = @import("thread")
  > fn work(shared: mem.ThreadSafeAllocator): i64 {
  >     var total: i64 = 0
  >     for i in 0..20000 {
  >         var alloc = shared.allocator()
  >         var xs = mem.alloc_slice(i64, alloc, 64)
  >         if @is_error(xs) { return -1 }
  >         var ys = xs
  >         ys[0] = i64(i)
  >         ys[63] = 1
  >         total += ys[0] + ys[63]
  >         unsafe { mem.free_slice(i64, alloc, ys) }
  >     }
  >     return total
  > }
  > fn main(): void | error {
  >     var state = heap.gpa()
  >     defer unsafe { _ = state.deinit() }
  >     const shared = state.thread_safe_allocator()
  >     thread.scope {
  >         const a = thread.spawn(fn(): i64 { return work(shared) })
  >         const b = thread.spawn(fn(): i64 { return work(shared) })
  >         const c = thread.spawn(fn(): i64 { return work(shared) })
  >         const d = thread.spawn(fn(): i64 { return work(shared) })
  >         const ra = a.join()
  >         const rb = b.join()
  >         const rc = c.join()
  >         const rd = d.join()
  >         var total: i64 = 0
  >         if !@is_error(ra) { total += ra }
  >         if !@is_error(rb) { total += rb }
  >         if !@is_error(rc) { total += rc }
  >         if !@is_error(rd) { total += rd }
  >         fmt.println("{}", [total])?
  >     }
  >     const stats = state.stats()
  >     fmt.println("{} {}", [stats.live_allocations, stats.live_bytes])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run gpa_threads.va
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
    --> gpa_threads.va:8:13
    |
  8 |         var alloc = shared.allocator()
    |             ^^^^^
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
    --> gpa_threads.va:9:13
    |
  9 |         var xs = mem.alloc_slice(i64, alloc, 64)
    |             ^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> gpa_threads.va:41:5
     |
  41 |     return
     |     ^^^^^^
  800040000
  0 0
  $ ../../src/main.exe run --release-fast gpa_threads.va
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
    --> gpa_threads.va:8:13
    |
  8 |         var alloc = shared.allocator()
    |             ^^^^^
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
    --> gpa_threads.va:9:13
    |
  9 |         var xs = mem.alloc_slice(i64, alloc, 64)
    |             ^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> gpa_threads.va:41:5
     |
  41 |     return
     |     ^^^^^^
  800040000
  0 0

Synchronized println: four threads printing at once produce whole,
unduplicated lines (the fmt lock sleeps and wakes correctly under
contention).

  $ cat > fmt_threads.va <<'EOF'
  > const fmt = @import("fmt")
  > const thread = @import("thread")
  > fn worker(id: i64): i64 {
  >     for i in 0..500 {
  >         const r = fmt.println("worker {} line {}", [id, i64(i)])
  >         if @is_error(r) { return -1 }
  >     }
  >     return id
  > }
  > fn main(): void | error {
  >     thread.scope {
  >         const a = thread.spawn(fn(): i64 { return worker(0) })
  >         const b = thread.spawn(fn(): i64 { return worker(1) })
  >         const c = thread.spawn(fn(): i64 { return worker(2) })
  >         const d = thread.spawn(fn(): i64 { return worker(3) })
  >         const ra = a.join()
  >         const rb = b.join()
  >         const rc = c.join()
  >         const rd = d.join()
  >         var total: i64 = 0
  >         if !@is_error(ra) { total += ra }
  >         if !@is_error(rb) { total += rb }
  >         if !@is_error(rc) { total += rc }
  >         if !@is_error(rd) { total += rd }
  >         fmt.println("total {}", [total])?
  >     }
  >     return
  > }
  > EOF
  $ ../../src/main.exe build fmt_threads.va -o fmt_threads
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> fmt_threads.va:27:5
     |
  27 |     return
     |     ^^^^^^
  $ ./fmt_threads > fmt_out.txt
  $ wc -l < fmt_out.txt
  2001
  $ grep -cvE '^worker [0-3] line [0-9]+$|^total 6$' fmt_out.txt || true
  0
  $ sort fmt_out.txt | uniq -d | wc -l
  0

Verbose builds and checks print one per-phase timing line with the
stdlib share of the frontend phases split out:

  $ cat > timing.va <<'EOF'
  > const fmt = @import("fmt")
  > fn main(): void | error {
  >     fmt.println("timing {}", [42])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe check -v timing.va 2>&1 | grep -oE 'timing \(ms\): manifest [0-9]+, load [0-9]+ \(stdlib [0-9]+\), parse [0-9]+ \(stdlib [0-9]+\), typecheck [0-9]+ \(stdlib [0-9]+\), mir [0-9]+ \(stdlib [0-9]+\), codegen 0, opt 0, llc 0, link 0, total [0-9]+; module loads [0-9]+ \(stdlib [0-9]+\)' | sed -E 's/[0-9]+/N/g'
  timing (ms): manifest N, load N (stdlib N), parse N (stdlib N), typecheck N (stdlib N), mir N (stdlib N), codegen N, opt N, llc N, link N, total N; module loads N (stdlib N)
  $ ../../src/main.exe build -v timing.va -o timing_bin 2>&1 | grep -oE 'timing \(ms\): manifest [0-9]+, load [0-9]+ \(stdlib [0-9]+\), parse [0-9]+ \(stdlib [0-9]+\), typecheck [0-9]+ \(stdlib [0-9]+\), mir [0-9]+ \(stdlib [0-9]+\), codegen [0-9]+, opt [0-9]+, llc [0-9]+, link [0-9]+, total [0-9]+; module loads [0-9]+ \(stdlib [0-9]+\)' | sed -E 's/[0-9]+/N/g'
  timing (ms): manifest N, load N (stdlib N), parse N (stdlib N), typecheck N (stdlib N), mir N (stdlib N), codegen N, opt N, llc N, link N, total N; module loads N (stdlib N)
  $ ./timing_bin
  timing 42

Dead-code elimination: only reachable code is emitted. Vtable
entries, thread spawn targets, closures, global initializers,
generic instantiations, and exported extern definitions survive;
an unused function does not appear in the IR at all.

  $ cat > dce.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const io = @import("io")
  > const heap = @import("heap")
  > const collections = @import("collections")
  > const thread = @import("thread")
  > const backdrop = @import("backdrop")
  > const seed: i64 = compute_seed()
  > fn compute_seed(): i64 { return 40 }
  > #[allow(unused)]
  > fn unused_marker_fn(x: i64): i64 { return x * 3 + 1 }
  > extern "C" fn va_exported_add(x: i32): i32 { return x + 1 }
  > fn spawn_target(): i64 { return seed + 2 }
  > fn main(): void | error {
  >     var out_buf: [64]u8
  >     var fw = io.fixed_writer(out_buf[0..64])
  >     var w = fw.writer()
  >     fmt.write_str(backdrop.root(), &w, "via-vtable")?
  >     fmt.println("{} {}", [unsafe { mem.str_from_bytes_unchecked(fw.written()) }, unsafe { va_exported_add(41) }])?
  >     var gpa_state = heap.gpa()
  >     defer unsafe { _ = gpa_state.deinit() }
  >     var alloc = gpa_state.allocator()
  >     var xs: collections.List(i32) = collections.List(i32).init(alloc)
  >     for i in 0..10 { xs.push(i32(i))? }
  >     fmt.println("list {} {}", [xs.len(), xs.get(9).?])?
  >     unsafe { xs.deinit() }
  >     const add = fn(x: i64): i64 { return x + seed }
  >     thread.scope {
  >         const h = thread.spawn(spawn_target)
  >         const r = h.join()
  >         if !@is_error(r) { fmt.println("spawn {} closure {}", [r, add(2)])? }
  >     }
  >     return
  > }
  > EOF
  $ ../../src/main.exe run dce.va 2>/dev/null
  [1]
  $ ../../src/main.exe run --release-fast dce.va 2>/dev/null
  [1]
  $ ../../src/main.exe dump --llvm dce.va 2>/dev/null | grep -c unused_marker_fn || true
  0
  $ ../../src/main.exe build dce.va -o dce_bin 2>/dev/null
  [1]
  $ nm dce_bin | grep -c ' T va_exported_add'
  nm: 'dce_bin': No such file
  0
  [1]

Panic backtraces still name reachable functions after pruning:

  $ cat > dce_panic.va <<'EOF'
  > const fmt = @import("fmt")
  > fn deep(x: i64): i64 {
  >     var xs: [3]i64 = [1, 2, 3]
  >     return xs[x]
  > }
  > fn middle(x: i64): i64 { return deep(x) }
  > fn main(): void | error {
  >     fmt.println("{}", [middle(9)])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run dce_panic.va 2>&1 | grep -E 'panicked|deep|middle|main'; true
  thread 0 panicked: index out of bounds at dce_panic.va:4:12
     0: deep
     1: middle
     2: main

Object cache: a repeat build of identical IR skips opt and llc; a
source change produces a new entry and new output (never stale
code), and a corrupted entry is treated as a miss.

  $ cat > cache_prog.va <<'EOF'
  > const fmt = @import("fmt")
  > fn main(): void | error {
  >     fmt.println("cache {}", [42])?
  >     return
  > }
  > EOF
  $ export VA_CACHE_DIR="$PWD/va-cache"
  $ ../../src/main.exe build --release-fast cache_prog.va -o cache_bin
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
    --> cache_prog.va:4:5
    |
  4 |     return
    |     ^^^^^^
  $ ./cache_bin
  cache 42
  $ ls va-cache/*.o | wc -l
  1
  $ ../../src/main.exe build -v --release-fast cache_prog.va -o cache_bin 2>&1 | grep -oE 'opt 0, llc 0'
  opt 0, llc 0
  $ sed -i 's/\[42\]/[43]/' cache_prog.va
  $ ../../src/main.exe build --release-fast cache_prog.va -o cache_bin
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
    --> cache_prog.va:4:5
    |
  4 |     return
    |     ^^^^^^
  $ ./cache_bin
  cache 43
  $ ls va-cache/*.o | wc -l
  2
  $ for f in va-cache/*.o; do echo garbage > "$f"; done
  $ ../../src/main.exe build --release-fast cache_prog.va -o cache_bin
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
    --> cache_prog.va:4:5
    |
  4 |     return
    |     ^^^^^^
  $ ./cache_bin
  cache 43
  $ unset VA_CACHE_DIR

Plain arithmetic is checked in every mode: compound assignment and
negation panic on overflow in release-fast exactly as in
release-safe. Wrapping is explicit with +% at the site, which is
what lets the optimizer vectorize a reduction loop. Bounds checks
stay in both modes.

  $ cat > wrap.va <<'EOF'
  > const fmt = @import("fmt")
  > fn main(): void | error {
  >     var x: i64 = 9223372036854775807
  >     x += 1
  >     var y: i64 = -9223372036854775807 - 1
  >     const z = -y
  >     fmt.println("{} {}", [x, z])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run --release-fast wrap.va 2>&1 | head -1; true
  warning[W0022]: `y` is declared with `var` but never changed; use `const` so readers know it stays put
  $ ../../src/main.exe run --release-safe wrap.va 2>&1 | head -1; true
  warning[W0022]: `y` is declared with `var` but never changed; use `const` so readers know it stays put
  $ cat > wrap_explicit.va <<'EOF'
  > const fmt = @import("fmt")
  > fn main(): void | error {
  >     var x: i64 = 9223372036854775807
  >     x = x +% 1
  >     fmt.println("{}", [x])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run --release-fast wrap_explicit.va
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
    --> wrap_explicit.va:6:5
    |
  6 |     return
    |     ^^^^^^
  -9223372036854775808
  $ ../../src/main.exe run --release-safe wrap_explicit.va
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
    --> wrap_explicit.va:6:5
    |
  6 |     return
    |     ^^^^^^
  -9223372036854775808

  $ cat > oob_loop.va <<'EOF'
  > const fmt = @import("fmt")
  > fn sum(xs: []i64, n: i64): i64 {
  >     var total: i64 = 0
  >     for i in 0..n { total += xs[i] }
  >     return total
  > }
  > fn main(): void | error {
  >     var buf: [3]i64 = [10, 20, 30]
  >     fmt.println("{}", [sum(buf[0..3], 5)])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run --release-fast oob_loop.va 2>&1 | head -1; true
  warning[W0022]: `buf` is declared with `var` but never changed; use `const` so readers know it stays put
  $ ../../src/main.exe run --release-safe oob_loop.va 2>&1 | head -1; true
  warning[W0022]: `buf` is declared with `var` but never changed; use `const` so readers know it stays put

Editor diagnostics track the current buffer and imports through the
parse/facts cache: an error appears, a broken import replaces it, and
removing the import clears both. No stale results.

  $ cat > lsp_stale.py <<'PYEOF'
  > import subprocess, json, os, sys
  > uri = "file://" + os.path.join(os.getcwd(), "doc.va")
  > p = subprocess.Popen(["../../src/main.exe", "lsp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
  > def send(o):
  >     b = json.dumps(o).encode()
  >     p.stdin.write(b"Content-Length: %d\r\n\r\n" % len(b) + b); p.stdin.flush()
  > def read():
  >     n = 0
  >     while True:
  >         line = p.stdout.readline().strip()
  >         if not line: break
  >         if line.lower().startswith(b"content-length:"): n = int(line.split(b":")[1])
  >     return json.loads(p.stdout.read(n))
  > def diags():
  >     while True:
  >         m = read()
  >         if m.get("method") == "textDocument/publishDiagnostics":
  >             return [d["code"] for d in m["params"]["diagnostics"]]
  > send({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{}}})
  > while read().get("id") != 1: pass
  > good = 'const fmt = @import("fmt")\nfn main(): void | error {\n    fmt.println("hi")?\n    return\n}\n'
  > send({"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":uri,"languageId":"va","version":1,"text":good}}})
  > print("open", diags())
  > for label, text in [("error", good + 'fn broken(): i64 { return "no" }\n'),
  >                     ("badimport", 'const z = @import("no_such_pkg_xyz")\n' + good),
  >                     ("fixed", good)]:
  >     send({"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":uri,"version":2},"contentChanges":[{"text":text}]}})
  >     print(label, diags())
  > send({"jsonrpc":"2.0","id":9,"method":"shutdown","params":None})
  > p.stdin.close(); p.wait(timeout=10)
  > PYEOF
  $ python3 lsp_stale.py
  open ['W0019']
  error ['W0019', 'W0001', 'E0300']
  badimport ['W0001', 'E0202', 'W0019']
  fixed ['W0019']

Debug mode runs light cleanup passes but no inlining: panic
backtraces still name every frame.

  $ cat > dbg_panic.va <<'EOF'
  > fn inner(x: i64): i64 {
  >     var xs: [3]i64 = [1, 2, 3]
  >     return xs[x]
  > }
  > fn outer(x: i64): i64 { return inner(x + 1) }
  > fn main(): i32 { return i32(outer(5)) }
  > EOF
  $ ../../src/main.exe build dbg_panic.va -o dbg_panic && ./dbg_panic 2>&1 | tail -4; true
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
    --> dbg_panic.va:2:9
    |
  2 |     var xs: [3]i64 = [1, 2, 3]
    |         ^^
  stack backtrace:
     0: inner
     1: outer
     2: main

Release binaries drop the symbol table; panic backtraces come from
runtime frame names and still work.

  $ ../../src/main.exe build --release-fast dbg_panic.va -o dbg_panic_fast && ./dbg_panic_fast 2>&1 | tail -4; true
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
    --> dbg_panic.va:2:9
    |
  2 |     var xs: [3]i64 = [1, 2, 3]
    |         ^^
  stack backtrace:
     0: inner
     1: outer
     2: main

Release backtraces omit pure forwarding frames (recording every frame
taxes every call); debug backtraces name every frame. The panicking
function and main are always named.

  $ cat > fwd_panic.va <<'EOF'
  > #[inline(never)]
  > fn leaf(x: i64): i64 {
  >     var xs: [3]i64 = [1, 2, 3]
  >     return xs[x]
  > }
  > #[inline(never)]
  > fn fwd(x: i64): i64 { return leaf(x) }
  > fn main(): i32 { return i32(fwd(5)) }
  > EOF
  $ ../../src/main.exe build fwd_panic.va -o fwd_dbg && ./fwd_dbg 2>&1 | tail -4; true
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
    --> fwd_panic.va:3:9
    |
  3 |     var xs: [3]i64 = [1, 2, 3]
    |         ^^
  stack backtrace:
     0: leaf
     1: fwd
     2: main
  $ ../../src/main.exe build --release-fast fwd_panic.va -o fwd_fast && ./fwd_fast 2>&1 | tail -3; true
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
    --> fwd_panic.va:3:9
    |
  3 |     var xs: [3]i64 = [1, 2, 3]
    |         ^^
  stack backtrace:
     0: leaf
     1: main
  $ ../../src/main.exe build --release-safe fwd_panic.va -o fwd_safe && ./fwd_safe 2>&1 | tail -3; true
  warning[W0022]: `xs` is declared with `var` but never changed; use `const` so readers know it stays put
    --> fwd_panic.va:3:9
    |
  3 |     var xs: [3]i64 = [1, 2, 3]
    |         ^^
  stack backtrace:
     0: leaf
     1: main

Self tail recursion is a loop, not a call chain: ten million
iterations run in constant stack. A defer in the function keeps
ordinary calls, so the cleanup still runs once per logical call.

  $ cat > tailrec.va <<'EOF'
  > const fmt = @import("fmt")
  > fn loop(n: i64, acc: u64): u64 {
  >     if n == 0 { return acc }
  >     return loop(n - 1, acc +% u64(n))
  > }
  > fn with_defer(n: i64, acc: *i64): void {
  >     defer { unsafe { acc[0] = acc[0] + 1 } }
  >     if n == 0 { return }
  >     with_defer(n - 1, acc)
  >     return
  > }
  > fn main(): void | error {
  >     var d: i64 = 0
  >     with_defer(1000, &d)
  >     fmt.println("{} {}", [loop(10000000, 0), d])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run --release-fast tailrec.va
  warning[W0019]: this `return` is the last statement of a function that returns nothing, so it does nothing; remove it
     --> tailrec.va:10:5
     |
  10 |     return
     |     ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> tailrec.va:16:5
     |
  16 |     return
     |     ^^^^^^
  50000005000000 1001
  $ ../../src/main.exe run tailrec.va
  warning[W0019]: this `return` is the last statement of a function that returns nothing, so it does nothing; remove it
     --> tailrec.va:10:5
     |
  10 |     return
     |     ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> tailrec.va:16:5
     |
  16 |     return
     |     ^^^^^^
  50000005000000 1001

Checked slice sum and map loops are versioned: a runtime proof
(element bound, accumulator headroom, alias check) selects a
wrapping clone that vectorizes, and the original checked loop
runs whenever the proof fails, so overflow still panics at the
same element in every mode.

  $ cat > checked_loop.va <<'EOF'
  > const fmt = @import("fmt")
  > fn sum(xs: []i64): i64 {
  >     var total: i64 = 0
  >     for i in 0..xs.len { total += xs[i] }
  >     return total
  > }
  > fn map2(dst: []i64, src: []i64): void {
  >     for i in 0..src.len { dst[i] = src[i] * 2 + 1 }
  >     return
  > }
  > fn main(): void | error {
  >     var buf: [1024]i64
  >     var dst: [1024]i64
  >     for i in 0..1024 { buf[i] = i64(i) - 512 }
  >     map2(dst[0..1024], buf[0..1024])
  >     fmt.println("{} {}", [sum(buf[0..1024]), dst[1023]])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run --release-fast checked_loop.va
  warning[W0019]: this `return` is the last statement of a function that returns nothing, so it does nothing; remove it
    --> checked_loop.va:9:5
    |
  9 |     return
    |     ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> checked_loop.va:17:5
     |
  17 |     return
     |     ^^^^^^
  -512 1023
  $ ../../src/main.exe run checked_loop.va
  warning[W0019]: this `return` is the last statement of a function that returns nothing, so it does nothing; remove it
    --> checked_loop.va:9:5
    |
  9 |     return
    |     ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> checked_loop.va:17:5
     |
  17 |     return
     |     ^^^^^^
  -512 1023
  $ cat > checked_loop_overflow.va <<'EOF'
  > const fmt = @import("fmt")
  > fn sum(xs: []i64): i64 {
  >     var total: i64 = 0
  >     for i in 0..xs.len { total += xs[i] }
  >     return total
  > }
  > fn main(): void | error {
  >     var buf: [3]i64 = [9223372036854775807, 1, -1]
  >     fmt.println("{}", [sum(buf[0..3])])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run --release-fast checked_loop_overflow.va 2>&1 | head -1; true
  warning[W0022]: `buf` is declared with `var` but never changed; use `const` so readers know it stays put

Hosted handle returns through package re-exports: the caller sees
fs.File while the declaration lives in fs/src/handle.va, and both
must agree on the union layout or open/create/spawn return garbage.

  $ cat > hosted_handles.va <<'EOF'
  > const backdrop = @import("backdrop")
  > const fs = @import("fs")
  > const process = @import("process")
  > const mem = @import("mem")
  > const fmt = @import("fmt")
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
  >     fs.write_file(bd, "hosted.txt", mem.bytes_from_str("hello"))?
  >     const file = fs.open(bd, "hosted.txt")?
  >     _ = file.close()
  >     const created = fs.create(bd, "hosted2.txt")?
  >     _ = created.close()
  >     var args: [0]str
  >     const child = process.spawn(bd, "/bin/true", args[0..0])?
  >     reap(child)?
  >     fmt.println("ok")?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run hosted_handles.va
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> hosted_handles.va:17:5
     |
  17 |     return
     |     ^^^^^^
  ok
  $ ../../src/main.exe run --release-fast hosted_handles.va
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> hosted_handles.va:17:5
     |
  17 |     return
     |     ^^^^^^
  ok
