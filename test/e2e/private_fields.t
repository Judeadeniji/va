Private fields cannot be forged or inspected through a type's
representation. Struct literals, field reads and writes, zeroing,
byte reinterpretation, and safe @bit_cast all respect the same field
visibility, for concrete types, generic instantiations, and types
from another package. Raw constructors require unsafe. Plain-data
types with public fields, and private types in their defining
module, keep working.

Zeroing cannot forge a handle, container, allocator, stream,
backdrop, sync type, atomic, or time value:

  $ cat > zeroed_forge.va <<'EOF'
  > const mem = @import("mem")
  > const fs = @import("fs")
  > const process = @import("process")
  > const heap = @import("heap")
  > const testing = @import("testing")
  > const collections = @import("collections")
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > const io = @import("io")
  > const thread = @import("thread")
  > const time = @import("time")
  > fn main(): i32 {
  >     var a = mem.zeroed(fs.File)
  >     var b = mem.zeroed(fs.FileReader)
  >     var c = mem.zeroed(fs.FileWriter)
  >     var d = mem.zeroed(process.Child)
  >     var e = mem.zeroed(heap.Gpa)
  >     var f = mem.zeroed(heap.Fixed)
  >     var g = mem.zeroed(heap.Arena)
  >     var h = mem.zeroed(heap.DebugAllocator)
  >     var i = mem.zeroed(testing.FailingAllocator)
  >     var j = mem.zeroed(collections.List(i64))
  >     var k = mem.zeroed(collections.Map(i64, i64))
  >     var l = mem.zeroed(collections.String)
  >     var m = mem.zeroed(sync.Mutex(i64))
  >     var n = mem.zeroed(sync.RwLock(i64))
  >     var o = mem.zeroed(sync.Once)
  >     var p = mem.zeroed(sync.OnceValue(i64))
  >     var q = mem.zeroed(sync.Channel(i64))
  >     var r = mem.zeroed(sync.Sender(i64))
  >     var s = mem.zeroed(sync.Receiver(i64))
  >     var t = mem.zeroed(sync.Frozen(i64))
  >     var u = mem.zeroed(sync.Semaphore)
  >     var v = mem.zeroed(sync.Condvar)
  >     var w = mem.zeroed(sync.WaitGroup)
  >     var x = mem.zeroed(sync.BytesChannel)
  >     var y = mem.zeroed(sync.AtomicBool)
  >     var z = mem.zeroed(sync.AtomicU64)
  >     var aa = mem.zeroed(backdrop.Backdrop)
  >     var ab = mem.zeroed(backdrop.OwnedBackdrop)
  >     var ac = mem.zeroed(backdrop.CancelSource)
  >     var ad = mem.zeroed(io.Reader)
  >     var ae = mem.zeroed(io.Writer)
  >     var af = mem.zeroed(mem.Allocator)
  >     var ag = mem.zeroed(mem.ThreadSafeAllocator)
  >     var ah = mem.zeroed(io.SliceReader)
  >     var ai = mem.zeroed(io.FixedWriter)
  >     var aj = mem.zeroed(thread.JoinHandle(i64))
  >     var ak = mem.zeroed(time.Duration)
  >     var al = mem.zeroed(time.Instant)
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check --error-limit=0 zeroed_forge.va 2>&1 | grep -ac 'error\[E0318\]'; ../../src/main.exe check --error-limit=0 zeroed_forge.va 2>/dev/null; echo exit=$?
  38
  exit=1

The other zeroing and byte-reinterpretation forms are gated by the
same classification:

  $ cat > forms_forge.va <<'EOF'
  > const mem = @import("mem")
  > const fs = @import("fs")
  > const sync = @import("sync")
  > const collections = @import("collections")
  > const heap = @import("heap")
  > const backdrop = @import("backdrop")
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     var files: [1]fs.File
  >     files[0] = fs.open(bd, "/etc/hosts")?
  >     mem.zero(fs.File, files[0..1])
  >     _ = files[0].close()
  >     var xs = mem.alloc_slice(sync.Mutex(i64), heap.page(), 1)?
  >     var p = mem.create(collections.List(i64), heap.page())?
  >     var bytes: [8]u8
  >     var a = mem.bytes_as_slice(fs.File, bytes[0..8])
  >     var b = mem.bytes_as_slice(sync.Mutex(i64), bytes[0..8])
  >     var c = mem.bytes_as_slice(collections.String, bytes[0..8])
  >     var strings: [1]collections.String
  >     strings[0] = collections.String.init(heap.page())
  >     var d = mem.slice_as_bytes(collections.String, strings[0..1])
  >     var lists: [1]collections.List(i64)
  >     lists[0] = collections.List(i64).init(heap.page())
  >     var e = mem.slice_as_bytes(collections.List(i64), lists[0..1])
  >     return
  > }
  > EOF
  $ ../../src/main.exe check --error-limit=0 forms_forge.va 2>&1 | grep -ac 'error\[E0318\]'; ../../src/main.exe check --error-limit=0 forms_forge.va 2>/dev/null; echo exit=$?
  11
  exit=1

Safe @bit_cast neither forges a private-field type nor exposes one
as an integer, including through a generic wrapper:

  $ cat > bitcast_forge.va <<'EOF'
  > const fs = @import("fs")
  > const process = @import("process")
  > const sync = @import("sync")
  > const time = @import("time")
  > const backdrop = @import("backdrop")
  > fn cast(T: type, x: i64): T {
  >     const v: T = @bit_cast(x)
  >     return v
  > }
  > fn main(): void | error {
  >     const a: fs.File = @bit_cast(i64(1))
  >     const b: process.Child = @bit_cast(i64(1))
  >     var c: sync.AtomicU64 = @bit_cast(u64(7))
  >     var d: time.Instant = @bit_cast(i64(0))
  >     const bd = backdrop.root()
  >     const file = fs.open(bd, "/etc/hosts")?
  >     const fd: i64 = @bit_cast(file)
  >     var mutex = sync.Mutex(i64).init_page(0)?
  >     const token: u64 = @bit_cast(mutex)
  >     const wrapped = cast(fs.File, 1)
  >     return
  > }
  > EOF
  $ ../../src/main.exe check --error-limit=0 bitcast_forge.va 2>&1 | grep -ac 'error\[E0400\]'; ../../src/main.exe check --error-limit=0 bitcast_forge.va 2>/dev/null; echo exit=$?
  7
  exit=1

Struct literals with unmarked fields are rejected from other packages,
including through type aliases for generic instantiations:

  $ cat > literal_forge.va <<'EOF'
  > const fs = @import("fs")
  > const process = @import("process")
  > const heap = @import("heap")
  > const testing = @import("testing")
  > const collections = @import("collections")
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > const io = @import("io")
  > const mem = @import("mem")
  > const L = collections.List(i64)
  > const M = collections.Map(i64, i64)
  > const Mu = sync.Mutex(i64)
  > const Once = sync.Once
  > fn main(): i32 {
  >     var buf: [8]u8
  >     const a = fs.File { fd: 1 }
  >     const b = fs.FileReader { fd: 1 }
  >     const c = fs.FileWriter { fd: 1 }
  >     const d = process.Child { pid: 1 }
  >     var e = heap.Gpa { state: &buf[0] }
  >     var f = heap.Fixed { buf: buf[0..8], offset: 0 }
  >     var g = heap.Arena { backing: heap.page() }
  >     var h = heap.DebugAllocator { violations: 0 }
  >     var i = testing.FailingAllocator { backing: heap.page(), fail_after: 0, allocations: 0, failures: 0 }
  >     var j = L { len: 5 }
  >     var k = M { len: 5 }
  >     var l = collections.String { bytes: L { len: 1 } }
  >     var m = Mu { token: 0 }
  >     var n = Once { token: 0 }
  >     var o = sync.AtomicU64 { value: 7 }
  >     const p = backdrop.Backdrop { node: &buf[0], reserved: &buf[0] }
  >     var q = backdrop.OwnedBackdrop { node: &buf[0], reserved: &buf[0] }
  >     var r = backdrop.CancelSource { node: &buf[0], reserved: &buf[0] }
  >     var s = io.Reader { ctx: &buf[0] }
  >     var t = io.Writer { ctx: &buf[0] }
  >     var u = mem.ThreadSafeAllocator { inner: heap.page() }
  >     var v = io.SliceReader { buf: buf[0..8], offset: 0 }
  >     var w = io.FixedWriter { buf: buf[0..8], len: 0 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check --error-limit=0 literal_forge.va 2>&1 | grep -ac 'error\[E0202\]'; ../../src/main.exe check --error-limit=0 literal_forge.va 2>/dev/null; echo exit=$?
  33
  exit=1

Reading or writing a private field of a real value is rejected:

  $ cat > mutation_forge.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > const collections = @import("collections")
  > const heap = @import("heap")
  > const sync = @import("sync")
  > const io = @import("io")
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     var file = fs.open(bd, "/etc/hosts")?
  >     file.fd = 1
  >     _ = file.close()
  >     var xs = collections.List(i64).init(heap.page())
  >     xs.len = 5
  >     var mutex = sync.Mutex(i64).init_page(0)?
  >     mutex.token = 0
  >     var gpa = heap.gpa()
  >     defer unsafe { _ = gpa.deinit() }
  >     gpa.state = 0
  >     var view = backdrop.root()
  >     view.node = 0
  >     var atomic = sync.atomic_u64(1)
  >     atomic.value = 7
  >     var writer = io.sink()
  >     const ctx = writer.ctx
  >     var alloc = heap.page()
  >     const actx = alloc.ctx
  >     return
  > }
  > EOF
  $ ../../src/main.exe check --error-limit=0 mutation_forge.va 2>&1 | grep -ac 'error\[E0202\]'; ../../src/main.exe check --error-limit=0 mutation_forge.va 2>/dev/null; echo exit=$?
  8
  exit=1

Raw constructors require unsafe in safe code:

  $ cat > raw_forge.va <<'EOF'
  > const mem = @import("mem")
  > const io = @import("io")
  > const heap = @import("heap")
  > const backdrop = @import("backdrop")
  > fn my_alloc(ctx: *u8, len: usize, align: usize): [*]u8 | mem.AllocError { return mem.AllocError.OutOfMemory }
  > fn my_resize(ctx: *u8, buf: [*]u8, old: usize, new: usize, align: usize): bool { return false }
  > fn my_remap(ctx: *u8, buf: [*]u8, old: usize, new: usize, align: usize): ?[*]u8 { return null }
  > fn my_free(ctx: *u8, buf: [*]u8, len: usize, align: usize): void { return }
  > fn my_read(bd: backdrop.Backdrop, ctx: *u8, buf: []u8): usize | io.IoError | backdrop.BackdropError { return usize(0) }
  > fn my_write(bd: backdrop.Backdrop, ctx: *u8, data: []const u8): usize | io.IoError | backdrop.BackdropError { return data.len }
  > fn my_flush(bd: backdrop.Backdrop, ctx: *u8): void | io.IoError | backdrop.BackdropError { return }
  > fn main(): i32 {
  >     var buf: [1]u8
  >     var a = mem.allocator_from_raw(&buf[0], my_alloc, my_resize, my_remap, my_free)
  >     var b = io.reader_from_raw(&buf[0], my_read)
  >     var c = io.writer_from_raw(&buf[0], my_write, my_flush)
  >     var d = mem.thread_safe_allocator_unchecked(heap.page())
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check --error-limit=0 raw_forge.va 2>&1 | grep -ac 'error\[E0400\]'; ../../src/main.exe check --error-limit=0 raw_forge.va 2>/dev/null; echo exit=$?
  4
  exit=1

A private-field type from another package is protected the same
way, while its constructor and accessor keep working:

  $ mkdir -p xlib xapp/src
  $ printf 'name = "xlib"\nversion = "0.1.0"\n' > xlib/va.toml
  $ cat > xlib/lib.va <<'EOF'
  > pub struct Wrap { value: i64 }
  > pub fn Wrap.get(self: Wrap): i64 { return self.value }
  > pub fn make(v: i64): Wrap { return Wrap { value: v } }
  > EOF
  $ printf 'name = "xapp"\nversion = "0.1.0"\n[dependencies]\nxlib = { path = "../xlib" }\n' > xapp/va.toml
  $ cat > xapp/src/main.va <<'EOF'
  > const mem = @import("mem")
  > const xlib = @import("xlib")
  > fn main(): i32 {
  >     const a = xlib.Wrap { value: 1 }
  >     const b = mem.zeroed(xlib.Wrap)
  >     const c: xlib.Wrap = @bit_cast(i64(7))
  >     var d = xlib.make(1)
  >     d.value = 2
  >     return i32(a.get() + b.get() + c.get() + d.get())
  > }
  > EOF
  $ ../../src/main.exe check xapp/src/main.va 2>&1 | grep -ac 'error\[E0202\]'
  2
  $ ../../src/main.exe check xapp/src/main.va 2>&1 | grep -ac 'error\[E0318\]'
  1
  $ ../../src/main.exe check xapp/src/main.va 2>&1 | grep -ac 'error\[E0400\]'
  1
  $ printf 'const xlib = @import("xlib")\nfn main(): i32 { return i32(xlib.make(42).get()) }\n' > xapp/src/main.va
  $ ../../src/main.exe run xapp/src/main.va; echo exit=$?
  exit=42

Positive controls: a private type in its defining module, an own
generic, plain-data public types, and the type predicates answering
false for protected types. Unsafe remains the assertion route:

  $ cat > positive.va <<'EOF'
  > const mem = @import("mem")
  > const fs = @import("fs")
  > const sync = @import("sync")
  > const heap = @import("heap")
  > const collections = @import("collections")
  > const time = @import("time")
  > struct Wrap { value: i64 }
  > fn Box(T: type): type {
  >     return struct { value: T }
  > }
  > const B = Box(i64)
  > fn main(): i32 {
  >     const a = mem.zeroed(Wrap)
  >     const b: Wrap = @bit_cast(i64(1))
  >     var c = B { value: 2 }
  >     var d = mem.zeroed(Box(i64))
  >     var entry = mem.zeroed(collections.Entry(i64, i64))
  >     var stats = heap.GpaStats { live_bytes: 1, live_allocations: 2, pages_held: 3 }
  >     var config = heap.DebugConfig { poison: true, canary: false }
  >     var date = time.Date { year: 2026, month: 12, day: 30 }
  >     assert(!@is_zero_valid(fs.File), "file not zero valid")
  >     assert(!@is_zero_valid(sync.Mutex(i64)), "mutex not zero valid")
  >     assert(!@is_any_bits_valid(fs.File), "file not any bits valid")
  >     if !@is_zero_valid(i32) { return 4 }
  >     const forged: fs.File = unsafe { @bit_cast(i64(-1)) }
  >     _ = forged.close()
  >     if a.value != 0 || b.value != 1 || c.value != 2 || d.value != 0 { return 5 }
  >     if entry.used || entry.deleted { return 6 }
  >     if stats.live_bytes + stats.live_allocations + stats.pages_held != 6 { return 7 }
  >     if !config.poison || config.canary { return 8 }
  >     if date.year != 2026 || date.month != 12 || date.day != 30 { return 9 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run positive.va; echo exit=$?
  warning[W0022]: `c` is declared with `var` but never changed; use `const` so readers know it stays put
     --> positive.va:15:9
     |
  15 |     var c = B { value: 2 }
     |         ^
  warning[W0022]: `d` is declared with `var` but never changed; use `const` so readers know it stays put
     --> positive.va:16:9
     |
  16 |     var d = mem.zeroed(Box(i64))
     |         ^
  warning[W0022]: `entry` is declared with `var` but never changed; use `const` so readers know it stays put
     --> positive.va:17:9
     |
  17 |     var entry = mem.zeroed(collections.Entry(i64, i64))
     |         ^^^^^
  warning[W0022]: `stats` is declared with `var` but never changed; use `const` so readers know it stays put
     --> positive.va:18:9
     |
  18 |     var stats = heap.GpaStats { live_bytes: 1, live_allocations: 2, pages_held: 3 }
     |         ^^^^^
  warning[W0022]: `config` is declared with `var` but never changed; use `const` so readers know it stays put
     --> positive.va:19:9
     |
  19 |     var config = heap.DebugConfig { poison: true, canary: false }
     |         ^^^^^^
  warning[W0022]: `date` is declared with `var` but never changed; use `const` so readers know it stays put
     --> positive.va:20:9
     |
  20 |     var date = time.Date { year: 2026, month: 12, day: 30 }
     |         ^^^^
  exit=42
