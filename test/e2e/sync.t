Atomics, synchronized println, and parallel_chunks. Ordering is
explicit and validated at compile time; an atomic is shared by
address inside thread.scope; parallel_chunks defines unequal
lengths, overlap, empty input, zero workers, and worker panic.

  $ cat > atomics.va <<'VAEOF'
  > const sync = @import("sync")
  > const thread = @import("thread")
  > fn main(): i32 {
  >     var counter = sync.atomic_i64(0)
  >     const shared = &counter
  >     thread.scope {
  >         const a = thread.spawn(fn(): void { _ = shared.fetch_add(10, sync.Ordering.acq_rel) })
  >         const b = thread.spawn(fn(): void { _ = shared.fetch_add(10, sync.Ordering.acq_rel) })
  >         const c = thread.spawn(fn(): void { _ = shared.fetch_add(10, sync.Ordering.acq_rel) })
  >         const d = thread.spawn(fn(): void { _ = shared.fetch_add(12, sync.Ordering.acq_rel) })
  >         _ = a.join()
  >         _ = b.join()
  >         _ = c.join()
  >         _ = d.join()
  >     }
  >     if counter.load(sync.Ordering.acquire) != 42 { return 1 }
  >     var flag = sync.atomic_bool(false)
  >     if flag.swap(true, sync.Ordering.seq_cst) { return 2 }
  >     if !flag.load(sync.Ordering.acquire) { return 3 }
  >     var small = sync.atomic_u8(250)
  >     if small.fetch_add(10, sync.Ordering.relaxed) != 250 { return 4 }
  >     if small.load(sync.Ordering.relaxed) != 4 { return 5 }
  >     var word = sync.atomic_u32(0xF0)
  >     if word.fetch_and(0x3C, sync.Ordering.acq_rel) != 0xF0 { return 6 }
  >     if word.load(sync.Ordering.acquire) != 0x30 { return 7 }
  >     var big = sync.atomic_u64(40)
  >     const cas = big.compare_exchange(40, 42, sync.Ordering.acq_rel, sync.Ordering.acquire)
  >     if cas.0 != 40 || !cas.1 { return 8 }
  >     const cas_fail = big.compare_exchange(40, 7, sync.Ordering.acq_rel, sync.Ordering.acquire)
  >     if cas_fail.0 != 42 || cas_fail.1 { return 9 }
  >     var signed = sync.atomic_i32(-5)
  >     if signed.fetch_sub(2, sync.Ordering.acq_rel) != -5 { return 10 }
  >     if signed.load(sync.Ordering.acquire) != -7 { return 11 }
  >     var count = sync.atomic_usize(1)
  >     count.store(42, sync.Ordering.release)
  >     if count.load(sync.Ordering.acquire) != 42 { return 12 }
  >     var delta = sync.atomic_isize(40)
  >     if delta.fetch_xor(2, sync.Ordering.acq_rel) != 40 { return 13 }
  >     if delta.load(sync.Ordering.acquire) != 42 { return 14 }
  >     var bytes: [3]u8 = [1, 2, 3]
  >     var ptr = sync.atomic_ptr(&bytes[0])
  >     const old = ptr.fetch_add(1, sync.Ordering.acq_rel)
  >     if old == null { return 15 }
  >     const now = ptr.load(sync.Ordering.acquire)
  >     if now == null { return 16 }
  >     sync.fence(sync.Ordering.seq_cst)
  >     return 42
  > }
  > VAEOF
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run --mode debug atomics.va; echo $?
  warning[W0022]: `bytes` is declared with `var` but never changed; use `const` so readers know it stays put
     --> atomics.va:40:9
     |
  40 |     var bytes: [3]u8 = [1, 2, 3]
     |         ^^^^^
  42
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run --mode release-safe atomics.va; echo $?
  warning[W0022]: `bytes` is declared with `var` but never changed; use `const` so readers know it stays put
     --> atomics.va:40:9
     |
  40 |     var bytes: [3]u8 = [1, 2, 3]
     |         ^^^^^
  42
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run --mode release-fast atomics.va; echo $?
  warning[W0022]: `bytes` is declared with `var` but never changed; use `const` so readers know it stays put
     --> atomics.va:40:9
     |
  40 |     var bytes: [3]u8 = [1, 2, 3]
     |         ^^^^^
  42
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run --mode release-small atomics.va; echo $?
  warning[W0022]: `bytes` is declared with `var` but never changed; use `const` so readers know it stays put
     --> atomics.va:40:9
     |
  40 |     var bytes: [3]u8 = [1, 2, 3]
     |         ^^^^^
  42

Invalid orderings are compile errors, and the ordering must be a
variant written at the call site.

  $ cat > bad_load.va <<'VAEOF'
  > const sync = @import("sync")
  > fn main(): i32 {
  >     var counter = sync.atomic_i64(0)
  >     return i32(counter.load(sync.Ordering.release))
  > }
  > VAEOF
  $ ../../src/main.exe check bad_load.va 2>&1 | grep -o 'E0318' | head -1
  E0318
  $ cat > bad_store.va <<'VAEOF'
  > const sync = @import("sync")
  > fn main(): i32 {
  >     var counter = sync.atomic_i64(0)
  >     counter.store(1, sync.Ordering.acquire)
  >     return 0
  > }
  > VAEOF
  $ ../../src/main.exe check bad_store.va 2>&1 | grep -o 'E0318' | head -1
  E0318
  $ cat > bad_fence.va <<'VAEOF'
  > const sync = @import("sync")
  > fn main(): i32 {
  >     sync.fence(sync.Ordering.relaxed)
  >     return 0
  > }
  > VAEOF
  $ ../../src/main.exe check bad_fence.va 2>&1 | grep -o 'E0318' | head -1
  E0318
  $ cat > bad_var.va <<'VAEOF'
  > const sync = @import("sync")
  > fn main(): i32 {
  >     var counter = sync.atomic_i64(0)
  >     const ord = sync.Ordering.acquire
  >     return i32(counter.load(ord))
  > }
  > VAEOF
  $ ../../src/main.exe check bad_var.va 2>&1 | grep -o 'E0318' | head -1
  E0318
  $ cat > bad_cas.va <<'VAEOF'
  > const sync = @import("sync")
  > fn main(): i32 {
  >     var counter = sync.atomic_i64(0)
  >     const r = counter.compare_exchange(0, 1, sync.Ordering.acquire, sync.Ordering.seq_cst)
  >     return if r.1 { 1 } else { 0 }
  > }
  > VAEOF
  $ ../../src/main.exe check bad_cas.va 2>&1 | grep -o 'E0318' | head -1
  E0318

parallel_chunks: normal transform, zero workers inline, empty
input, more workers than elements, and worker panic returned as
PanicError after joining.

  $ cat > parallel.va <<'VAEOF'
  > const thread = @import("thread")
  > fn double_chunk(input: []const i32, output: []i32): void {
  >     var i: usize = 0
  >     while i < input.len {
  >         output[i] = input[i] * 2
  >         i = i + 1
  >     }
  >     return
  > }
  > fn boom_chunk(input: []const i32, output: []i32): void {
  >     if input.len > 0 && input[0] == 1 { panic("boom") }
  >     double_chunk(input, output)
  >     return
  > }
  > fn main(): i32 {
  >     const input = [1, 2, 3, 4, 5, 6, 7, 8]
  >     var output = [0, 0, 0, 0, 0, 0, 0, 0]
  >     const r = thread.parallel_chunks(i32, i32, input[0..8], output[0..8], 4, double_chunk)
  >     if @is_error(r) { return 1 }
  >     if output[0] != 2 || output[3] != 8 || output[7] != 16 { return 2 }
  >     var inline_out = [0, 0, 0, 0]
  >     const r0 = thread.parallel_chunks(i32, i32, input[0..4], inline_out[0..4], 0, double_chunk)
  >     if @is_error(r0) { return 3 }
  >     if inline_out[3] != 8 { return 4 }
  >     const empty_in: []const i32 = []
  >     var empty_out: []i32 = []
  >     const re = thread.parallel_chunks(i32, i32, empty_in, empty_out, 4, boom_chunk)
  >     if @is_error(re) { return 5 }
  >     var many_out = [0, 0]
  >     const rm = thread.parallel_chunks(i32, i32, input[0..2], many_out[0..2], 64, double_chunk)
  >     if @is_error(rm) { return 6 }
  >     if many_out[1] != 4 { return 7 }
  >     var panic_out = [0, 0, 0, 0]
  >     const rp = thread.parallel_chunks(i32, i32, input[0..4], panic_out[0..4], 2, boom_chunk)
  >     if !@is_error(rp) { return 8 }
  >     return 42
  > }
  > VAEOF
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run --mode debug parallel.va; echo $?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
    --> parallel.va:8:5
    |
  8 |     return
    |     ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> parallel.va:13:5
     |
  13 |     return
     |     ^^^^^^
  warning[W0022]: `output` is declared with `var` but never changed; use `const` so readers know it stays put
     --> parallel.va:17:9
     |
  17 |     var output = [0, 0, 0, 0, 0, 0, 0, 0]
     |         ^^^^^^
  warning[W0022]: `inline_out` is declared with `var` but never changed; use `const` so readers know it stays put
     --> parallel.va:21:9
     |
  21 |     var inline_out = [0, 0, 0, 0]
     |         ^^^^^^^^^^
  warning[W0022]: `empty_out` is declared with `var` but never changed; use `const` so readers know it stays put
     --> parallel.va:26:9
     |
  26 |     var empty_out: []i32 = []
     |         ^^^^^^^^^
  warning[W0022]: `many_out` is declared with `var` but never changed; use `const` so readers know it stays put
     --> parallel.va:29:9
     |
  29 |     var many_out = [0, 0]
     |         ^^^^^^^^
  warning[W0022]: `panic_out` is declared with `var` but never changed; use `const` so readers know it stays put
     --> parallel.va:33:9
     |
  33 |     var panic_out = [0, 0, 0, 0]
     |         ^^^^^^^^^
  42
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run --mode release-fast parallel.va; echo $?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
    --> parallel.va:8:5
    |
  8 |     return
    |     ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> parallel.va:13:5
     |
  13 |     return
     |     ^^^^^^
  warning[W0022]: `output` is declared with `var` but never changed; use `const` so readers know it stays put
     --> parallel.va:17:9
     |
  17 |     var output = [0, 0, 0, 0, 0, 0, 0, 0]
     |         ^^^^^^
  warning[W0022]: `inline_out` is declared with `var` but never changed; use `const` so readers know it stays put
     --> parallel.va:21:9
     |
  21 |     var inline_out = [0, 0, 0, 0]
     |         ^^^^^^^^^^
  warning[W0022]: `empty_out` is declared with `var` but never changed; use `const` so readers know it stays put
     --> parallel.va:26:9
     |
  26 |     var empty_out: []i32 = []
     |         ^^^^^^^^^
  warning[W0022]: `many_out` is declared with `var` but never changed; use `const` so readers know it stays put
     --> parallel.va:29:9
     |
  29 |     var many_out = [0, 0]
     |         ^^^^^^^^
  warning[W0022]: `panic_out` is declared with `var` but never changed; use `const` so readers know it stays put
     --> parallel.va:33:9
     |
  33 |     var panic_out = [0, 0, 0, 0]
     |         ^^^^^^^^^
  42

Unequal lengths and overlapping storage panic before workers run.

  $ cat > parallel_unequal.va <<'VAEOF'
  > const thread = @import("thread")
  > fn work(_input: []const i32, _output: []i32): void { }
  > fn main(): i32 {
  >     const input = [1, 2, 3]
  >     var output = [0, 0]
  >     const r = thread.parallel_chunks(i32, i32, input[0..3], output[0..2], 2, work)
  >     return if @is_error(r) { 1 } else { 0 }
  > }
  > VAEOF
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run parallel_unequal.va > unequal.out 2>&1; echo $?
  101
  $ grep -o 'lengths differ' unequal.out
  lengths differ
  $ cat > parallel_overlap.va <<'VAEOF'
  > const thread = @import("thread")
  > fn work(_input: []const i32, _output: []i32): void { }
  > fn main(): i32 {
  >     var data = [1, 2, 3, 4]
  >     const r = thread.parallel_chunks(i32, i32, data[0..3], data[1..4], 2, work)
  >     return if @is_error(r) { 1 } else { 0 }
  > }
  > VAEOF
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run parallel_overlap.va > overlap.out 2>&1; echo $?
  101
  $ grep -o 'overlap' overlap.out | head -1
  overlap

Element types that could alias outside their chunk, and worker
function values with unknown captures, are compile errors.

  $ cat > parallel_elem.va <<'VAEOF'
  > const thread = @import("thread")
  > fn work(input: []const []i32, output: []i32): void { return }
  > fn main(): i32 {
  >     const a = [1]
  >     const input = [a[0..1]]
  >     var output = [0]
  >     const r = thread.parallel_chunks([]i32, i32, input[0..1], output[0..1], 1, work)
  >     return if @is_error(r) { 1 } else { 0 }
  > }
  > VAEOF
  $ ../../src/main.exe check parallel_elem.va 2>&1 | grep -o 'E0514' | head -1
  E0514
  $ cat > parallel_fnparam.va <<'VAEOF'
  > const thread = @import("thread")
  > fn run(f: fn(input: []const i32, output: []i32): void): i32 {
  >     const input = [1]
  >     var output = [0]
  >     const r = thread.parallel_chunks(i32, i32, input[0..1], output[0..1], 1, f)
  >     return if @is_error(r) { 1 } else { 0 }
  > }
  > fn work(input: []const i32, output: []i32): void { output[0] = input[0] }
  > fn main(): i32 { return run(work) }
  > VAEOF
  $ ../../src/main.exe check parallel_fnparam.va 2>&1 | grep -o 'E0514' | head -1
  E0514

Each println call is one synchronized unit, so concurrent lines
stay whole. Arguments evaluate before the lock, so a nested
println cannot deadlock.

  $ cat > println_sync.va <<'VAEOF'
  > const thread = @import("thread")
  > const fmt = @import("fmt")
  > const io = @import("io")
  > fn worker(id: i32): void {
  >     var i = 0
  >     while i < 50 {
  >         _ = fmt.println("worker {} line {} padding padding padding", [id, i])
  >         i = i + 1
  >     }
  >     return
  > }
  > fn main(): void | io.IoError {
  >     thread.scope {
  >         const a = thread.spawn(fn(): void { worker(0) })
  >         const b = thread.spawn(fn(): void { worker(1) })
  >         const c = thread.spawn(fn(): void { worker(2) })
  >         const d = thread.spawn(fn(): void { worker(3) })
  >         _ = a.join()
  >         _ = b.join()
  >         _ = c.join()
  >         _ = d.join()
  >     }
  >     return
  > }
  > VAEOF
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run println_sync.va > lines.txt; echo $?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> println_sync.va:10:5
     |
  10 |     return
     |     ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> println_sync.va:23:5
     |
  23 |     return
     |     ^^^^^^
  0
  $ wc -l < lines.txt
  200
  $ grep -cvE '^worker [0-3] line [0-9]+ padding padding padding$' lines.txt || true
  0
  $ cat > println_nested.va <<'VAEOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > fn inner(): i32 {
  >     _ = fmt.println("inner")
  >     return 42
  > }
  > fn main(): void | io.IoError {
  >     fmt.println("outer {}", [inner()])?
  >     return
  > }
  > VAEOF
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run println_nested.va
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
    --> println_nested.va:9:5
    |
  9 |     return
    |     ^^^^^^
  inner
  outer 42


Mutex, RwLock, Frozen, channels, Once, Semaphore, WaitGroup, and
Condvar (decision 0088). Handles are must-consume, share() is the
only way to get another handle, and callback places cannot escape.

  $ cat > primitives.va <<'VAEOF'
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > const mem = @import("mem")
  > struct Row { pub name: str, pub values: []i64 }
  > struct Table { pub rows: []Row, pub title: str }
  > fn run(): i32 | mem.AllocError | backdrop.BackdropError | sync.RecvError | sync.FreezeError | sync.BytesRecvError {
  >     const bd = backdrop.root()
  >     const lock = sync.RwLock(i64).init_page(40)?
  >     defer lock.deinit()
  >     lock.write(bd, fn(n: *i64): void {
  >         *n = *n + 2
  >         return
  >     })?
  >     if lock.get(bd)? != 42 { return 1 }
  >     const once = sync.Once.init_page()?
  >     defer once.deinit()
  >     var calls = sync.atomic_i64(0)
  >     const calls_ptr = &calls
  >     once.call(bd, fn(): void {
  >         _ = calls_ptr.fetch_add(1, sync.Ordering.seq_cst)
  >         return
  >     })?
  >     once.call(bd, fn(): void {
  >         _ = calls_ptr.fetch_add(1, sync.Ordering.seq_cst)
  >         return
  >     })?
  >     if calls_ptr.load(sync.Ordering.seq_cst) != 1 || !once.is_done() { return 2 }
  >     const sem = sync.Semaphore.init_page(1, 1)?
  >     defer sem.deinit()
  >     sem.acquire(bd)?
  >     if sem.try_acquire() { return 3 }
  >     sem.release()
  >     const wg = sync.WaitGroup.init_page()?
  >     defer wg.deinit()
  >     wg.add(1)
  >     wg.done()
  >     wg.wait(bd)?
  >     const pair = sync.Channel(i64).init_page(2)?
  >     const tx = pair.0
  >     const rx = pair.1
  >     defer rx.deinit()
  >     const sent = tx.send(bd, 42)
  >     tx.close()
  >     if sent != null { return 5 }
  >     if rx.recv(bd)? != 42 { return 6 }
  >     if !@is_error(rx.recv(bd)) { return 7 }
  >     const bpair = sync.BytesChannel.init_page(2, 8)?
  >     const btx = bpair.0
  >     const brx = bpair.1
  >     defer brx.deinit()
  >     const bsent = btx.send(bd, "hello")
  >     btx.close()
  >     if bsent != null { return 8 }
  >     var buf: [8]u8 = [0, 0, 0, 0, 0, 0, 0, 0]
  >     if brx.recv(bd, buf[0..8])? != 5 { return 9 }
  >     var values: [3]i64 = [1, 2, 3]
  >     var rows: [1]Row = [Row { name: "r", values: values[0..3] }]
  >     const frozen = sync.Frozen(Table).freeze_page(Table { rows: rows[0..1], title: "t" })?
  >     defer frozen.deinit()
  >     values[0] = 99
  >     const first = frozen.read(fn(view: sync.View(Table)): i64 { return view.rows[0].values[0] })
  >     if first != 1 { return 10 }
  >     return 42
  > }
  > fn main(): i32 {
  >     const r = run()
  >     if @is_error(r) { return 1 }
  >     return r
  > }
  > VAEOF
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run --mode debug primitives.va; echo $?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> primitives.va:12:9
     |
  12 |         return
     |         ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> primitives.va:21:9
     |
  21 |         return
     |         ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> primitives.va:25:9
     |
  25 |         return
     |         ^^^^^^
  warning[W0022]: `buf` is declared with `var` but never changed; use `const` so readers know it stays put
     --> primitives.va:54:9
     |
  54 |     var buf: [8]u8 = [0, 0, 0, 0, 0, 0, 0, 0]
     |         ^^^
  warning[W0022]: `rows` is declared with `var` but never changed; use `const` so readers know it stays put
     --> primitives.va:57:9
     |
  57 |     var rows: [1]Row = [Row { name: "r", values: values[0..3] }]
     |         ^^^^
  42
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run --mode release-safe primitives.va; echo $?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> primitives.va:12:9
     |
  12 |         return
     |         ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> primitives.va:21:9
     |
  21 |         return
     |         ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> primitives.va:25:9
     |
  25 |         return
     |         ^^^^^^
  warning[W0022]: `buf` is declared with `var` but never changed; use `const` so readers know it stays put
     --> primitives.va:54:9
     |
  54 |     var buf: [8]u8 = [0, 0, 0, 0, 0, 0, 0, 0]
     |         ^^^
  warning[W0022]: `rows` is declared with `var` but never changed; use `const` so readers know it stays put
     --> primitives.va:57:9
     |
  57 |     var rows: [1]Row = [Row { name: "r", values: values[0..3] }]
     |         ^^^^
  42
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run --mode release-fast primitives.va; echo $?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> primitives.va:12:9
     |
  12 |         return
     |         ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> primitives.va:21:9
     |
  21 |         return
     |         ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> primitives.va:25:9
     |
  25 |         return
     |         ^^^^^^
  warning[W0022]: `buf` is declared with `var` but never changed; use `const` so readers know it stays put
     --> primitives.va:54:9
     |
  54 |     var buf: [8]u8 = [0, 0, 0, 0, 0, 0, 0, 0]
     |         ^^^
  warning[W0022]: `rows` is declared with `var` but never changed; use `const` so readers know it stays put
     --> primitives.va:57:9
     |
  57 |     var rows: [1]Row = [Row { name: "r", values: values[0..3] }]
     |         ^^^^
  42
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run --mode release-small primitives.va; echo $?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> primitives.va:12:9
     |
  12 |         return
     |         ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> primitives.va:21:9
     |
  21 |         return
     |         ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> primitives.va:25:9
     |
  25 |         return
     |         ^^^^^^
  warning[W0022]: `buf` is declared with `var` but never changed; use `const` so readers know it stays put
     --> primitives.va:54:9
     |
  54 |     var buf: [8]u8 = [0, 0, 0, 0, 0, 0, 0, 0]
     |         ^^^
  warning[W0022]: `rows` is declared with `var` but never changed; use `const` so readers know it stays put
     --> primitives.va:57:9
     |
  57 |     var rows: [1]Row = [Row { name: "r", values: values[0..3] }]
     |         ^^^^
  42

  $ cat > mutex_exact.va <<'VAEOF'
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > const thread = @import("thread")
  > const mem = @import("mem")
  > fn worker(shared: sync.Mutex(i64)): void {
  >     defer shared.deinit()
  >     var j: i64 = 0
  >     while j < 250 {
  >         const r = shared.with(backdrop.root(), fn(n: *i64): void {
  >             *n = *n + 1
  >             return
  >         })
  >         if @is_error(r) { return }
  >         j = j + 1
  >     }
  >     return
  > }
  > fn run(): i32 | mem.AllocError | backdrop.BackdropError {
  >     const counter = sync.Mutex(i64).init_page(0)?
  >     defer counter.deinit()
  >     thread.scope {
  >         const s1 = counter.share()
  >         const h1 = thread.spawn(fn(): void {
  >             worker(s1)
  >             return
  >         })
  >         const s2 = counter.share()
  >         const h2 = thread.spawn(fn(): void {
  >             worker(s2)
  >             return
  >         })
  >         const s3 = counter.share()
  >         const h3 = thread.spawn(fn(): void {
  >             worker(s3)
  >             return
  >         })
  >         const s4 = counter.share()
  >         const h4 = thread.spawn(fn(): void {
  >             worker(s4)
  >             return
  >         })
  >         _ = h1.join()
  >         _ = h2.join()
  >         _ = h3.join()
  >         _ = h4.join()
  >     }
  >     if counter.get(backdrop.root())? != 1000 { return 1 }
  >     return 42
  > }
  > fn main(): i32 {
  >     const r = run()
  >     if @is_error(r) { return 1 }
  >     return r
  > }
  > VAEOF
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run mutex_exact.va; echo $?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mutex_exact.va:11:13
     |
  11 |             return
     |             ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mutex_exact.va:16:5
     |
  16 |     return
     |     ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mutex_exact.va:25:13
     |
  25 |             return
     |             ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mutex_exact.va:30:13
     |
  30 |             return
     |             ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mutex_exact.va:35:13
     |
  35 |             return
     |             ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mutex_exact.va:40:13
     |
  40 |             return
     |             ^^^^^^
  42

Break programs: returning the callback place, stashing it through a
helper, copying a handle, forgetting a handle, a container payload,
and returning a Frozen view are all compile errors.

  $ cat > break_return.va <<'VAEOF'
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > const mem = @import("mem")
  > fn run(): i32 | mem.AllocError | backdrop.BackdropError {
  >     const m = sync.Mutex(i64).init_page(0)?
  >     defer m.deinit()
  >     const p = m.with(backdrop.root(), fn(n: *i64): *i64 { return n })?
  >     _ = p
  >     return 42
  > }
  > fn main(): i32 {
  >     const r = run()
  >     if @is_error(r) { return 1 }
  >     return r
  > }
  > VAEOF
  $ timeout 60 ../../src/main.exe check break_return.va 2>&1 | grep -o 'E0515' | head -1
  E0515
  $ cat > break_stash.va <<'VAEOF'
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > const mem = @import("mem")
  > struct Box { pub p: *i64 }
  > fn stash(box: *Box, p: *i64): void {
  >     unsafe { (*box).p = p }
  >     return
  > }
  > fn run(): i32 | mem.AllocError | backdrop.BackdropError {
  >     const m = sync.Mutex(i64).init_page(0)?
  >     defer m.deinit()
  >     var cell: i64 = 0
  >     var box = Box { p: &cell }
  >     m.with(backdrop.root(), fn(n: *i64): void {
  >         stash(&box, n)
  >         return
  >     })?
  >     return 42
  > }
  > fn main(): i32 {
  >     const r = run()
  >     if @is_error(r) { return 1 }
  >     return r
  > }
  > VAEOF
  $ timeout 60 ../../src/main.exe check break_stash.va 2>&1 | grep -o 'E0510' | head -1
  E0510
  $ cat > break_copy.va <<'VAEOF'
  > const sync = @import("sync")
  > const mem = @import("mem")
  > fn run(): i32 | mem.AllocError {
  >     const m = sync.Mutex(i64).init_page(0)?
  >     const copy = m
  >     copy.deinit()
  >     m.deinit()
  >     return 42
  > }
  > fn main(): i32 {
  >     const r = run()
  >     if @is_error(r) { return 1 }
  >     return r
  > }
  > VAEOF
  $ timeout 60 ../../src/main.exe check break_copy.va 2>&1 | grep -o 'E0502' | head -1
  E0502
  $ cat > break_forgotten.va <<'VAEOF'
  > const sync = @import("sync")
  > const mem = @import("mem")
  > fn run(): i32 | mem.AllocError {
  >     const m = sync.Mutex(i64).init_page(0)?
  >     return 42
  > }
  > fn main(): i32 {
  >     const r = run()
  >     if @is_error(r) { return 1 }
  >     return r
  > }
  > VAEOF
  $ timeout 60 ../../src/main.exe check break_forgotten.va 2>&1 | grep -o 'E0501' | head -1
  E0501
  $ cat > break_container.va <<'VAEOF'
  > const sync = @import("sync")
  > const collections = @import("collections")
  > const mem = @import("mem")
  > fn run(): i32 | mem.AllocError {
  >     var buf: [4]i64 = [0, 0, 0, 0]
  >     var xs: collections.List(i64) = collections.List(i64).on_buf(buf[0..4])
  >     const m = sync.Mutex(collections.List(i64)).init_page(xs)?
  >     defer m.deinit()
  >     return 42
  > }
  > fn main(): i32 {
  >     const r = run()
  >     if @is_error(r) { return 1 }
  >     return r
  > }
  > VAEOF
  $ timeout 60 ../../src/main.exe check break_container.va 2>&1 | grep -o 'E0515' | head -1
  E0515
  $ cat > break_view.va <<'VAEOF'
  > const sync = @import("sync")
  > const mem = @import("mem")
  > fn run(): i32 | sync.FreezeError {
  >     var values: [2]i64 = [1, 2]
  >     const frozen = sync.Frozen([]i64).freeze_page(values[0..2])?
  >     defer frozen.deinit()
  >     const view = frozen.read(fn(v: sync.View([]i64)): []const i64 { return v })
  >     if view[0] == 1 { return 42 }
  >     return 2
  > }
  > fn main(): i32 {
  >     const r = run()
  >     if @is_error(r) { return 1 }
  >     return r
  > }
  > VAEOF
  $ timeout 60 ../../src/main.exe check break_view.va 2>&1 | grep -o 'E0515' | head -1
  E0515

