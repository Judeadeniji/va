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
  $ timeout 10 ../../src/main.exe run --mode debug atomics.va; echo $?
  42
  $ timeout 10 ../../src/main.exe run --mode release-safe atomics.va; echo $?
  42
  $ timeout 10 ../../src/main.exe run --mode release-fast atomics.va; echo $?
  42
  $ timeout 10 ../../src/main.exe run --mode release-small atomics.va; echo $?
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
  $ timeout 10 ../../src/main.exe run --mode debug parallel.va; echo $?
  42
  $ timeout 10 ../../src/main.exe run --mode release-fast parallel.va; echo $?
  42

Unequal lengths and overlapping storage panic before workers run.

  $ cat > parallel_unequal.va <<'VAEOF'
  > const thread = @import("thread")
  > fn work(input: []const i32, output: []i32): void { return }
  > fn main(): i32 {
  >     const input = [1, 2, 3]
  >     var output = [0, 0]
  >     const r = thread.parallel_chunks(i32, i32, input[0..3], output[0..2], 2, work)
  >     return if @is_error(r) { 1 } else { 0 }
  > }
  > VAEOF
  $ timeout 10 ../../src/main.exe run parallel_unequal.va > unequal.out 2>&1; echo $?
  101
  $ grep -o 'lengths differ' unequal.out
  lengths differ
  $ cat > parallel_overlap.va <<'VAEOF'
  > const thread = @import("thread")
  > fn work(input: []const i32, output: []i32): void { return }
  > fn main(): i32 {
  >     var data = [1, 2, 3, 4]
  >     const r = thread.parallel_chunks(i32, i32, data[0..3], data[1..4], 2, work)
  >     return if @is_error(r) { 1 } else { 0 }
  > }
  > VAEOF
  $ timeout 10 ../../src/main.exe run parallel_overlap.va > overlap.out 2>&1; echo $?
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
  $ timeout 10 ../../src/main.exe run println_sync.va > lines.txt; echo $?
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
  $ timeout 10 ../../src/main.exe run println_nested.va
  inner
  outer 42

