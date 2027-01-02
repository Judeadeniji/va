Generic must-consume handles reached from another module: sync
Mutex, channel, and share() compile and run from user code, the
other sync primitives finish cleanly, and a user generic handle
defined in a second module is enforced. The private helpers inside
sync methods take self by value; they borrow, they do not forget it.

  $ cat > sync_handles.va <<'VAEOF'
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > fn run(): i32 | error {
  >     const bd = backdrop.root()
  >     const counter = sync.Mutex(i64).init_page(40)?
  >     defer counter.deinit()
  >     const other: sync.Mutex(i64) = counter.share()
  >     defer other.deinit()
  >     counter.with(bd, fn(n: *i64): void {
  >         *n = *n + 1
  >     })?
  >     if other.get(bd)? != 41 { return 1 }
  >     const pair = sync.Channel(i64).init_page(2)?
  >     const tx = pair.0
  >     const rx = pair.1
  >     defer rx.deinit()
  >     const sent = tx.send(bd, 42)
  >     tx.close()
  >     if sent != null { return 2 }
  >     if rx.recv(bd)? != 42 { return 3 }
  >     return 42
  > }
  > fn main(): i32 {
  >     const r = run()
  >     if @is_error(r) { return 1 }
  >     return r
  > }
  > VAEOF
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run sync_handles.va; echo exit=$?
  exit=42

  $ cat > primitives.va <<'VAEOF'
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > fn run(): i32 | error {
  >     const bd = backdrop.root()
  >     const lock = sync.RwLock(i64).init_page(40)?
  >     defer lock.deinit()
  >     lock.write(bd, fn(n: *i64): void {
  >         *n = *n + 2
  >     })?
  >     if lock.get(bd)? != 42 { return 1 }
  >     const frozen = sync.Frozen(i64).freeze_page(42)?
  >     defer frozen.deinit()
  >     if frozen.read(fn(view: sync.View(i64)): i64 { return view }) != 42 { return 2 }
  >     const once_value = sync.OnceValue(i64).init_page()?
  >     defer once_value.deinit()
  >     const once_other: sync.OnceValue(i64) = once_value.share()
  >     once_other.deinit()
  >     const once = sync.Once.init_page()?
  >     defer once.deinit()
  >     var calls = sync.atomic_i64(0)
  >     const calls_ptr = &calls
  >     once.call(bd, fn(): void {
  >         _ = calls_ptr.fetch_add(1, sync.Ordering.seq_cst)
  >     })?
  >     if calls_ptr.load(sync.Ordering.seq_cst) != 1 { return 4 }
  >     const sem = sync.Semaphore.init_page(1, 1)?
  >     defer sem.deinit()
  >     sem.acquire(bd)?
  >     if sem.try_acquire() { return 5 }
  >     sem.release()
  >     const wg = sync.WaitGroup.init_page()?
  >     defer wg.deinit()
  >     wg.add(1)
  >     wg.done()
  >     wg.wait(bd)?
  >     const cond = sync.Condvar.init_page()?
  >     defer cond.deinit()
  >     cond.signal()
  >     cond.broadcast()
  >     const m = sync.Mutex(i64).init_page(42)?
  >     defer m.deinit()
  >     m.wait_until(bd, cond, fn(n: *i64): bool { return *n == 42 })?
  >     const bpair = sync.BytesChannel.init_page(2, 8)?
  >     const btx = bpair.0
  >     const brx = bpair.1
  >     defer brx.deinit()
  >     const bsent = btx.send(bd, "hello")
  >     btx.close()
  >     if bsent != null { return 6 }
  >     var buf: [8]u8 = [0, 0, 0, 0, 0, 0, 0, 0]
  >     if brx.recv(bd, buf[0..8])? != 5 { return 7 }
  >     return 42
  > }
  > fn main(): i32 {
  >     const r = run()
  >     if @is_error(r) { return 1 }
  >     return r
  > }
  > VAEOF
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run primitives.va; echo exit=$?
  exit=42

Forgetting a handle, a share, or a sender is still an error, and
the error names the finishers.

  $ cat > forgotten_mutex.va <<'VAEOF'
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > fn run(): i64 | error {
  >     const m = sync.Mutex(i64).init_page(42)?
  >     return m.get(backdrop.root())?
  > }
  > fn main(): i32 {
  >     const r = run()
  >     if @is_error(r) { return 1 }
  >     return 0
  > }
  > VAEOF
  $ timeout 60 ../../src/main.exe check forgotten_mutex.va 2>&1 | grep -o 'E0501]: `m` is never finished' | head -1
  E0501]: `m` is never finished

  $ cat > forgotten_share.va <<'VAEOF'
  > const sync = @import("sync")
  > fn run(): i32 | error {
  >     const m = sync.Mutex(i64).init_page(42)?
  >     defer m.deinit()
  >     const other: sync.Mutex(i64) = m.share()
  >     return 42
  > }
  > fn main(): i32 {
  >     const r = run()
  >     if @is_error(r) { return 1 }
  >     return r
  > }
  > VAEOF
  $ timeout 60 ../../src/main.exe check forgotten_share.va 2>&1 | grep -o 'E0501]: `other` is never finished' | head -1
  E0501]: `other` is never finished

  $ cat > forgotten_sender.va <<'VAEOF'
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > fn run(): i32 | error {
  >     const pair = sync.Channel(i64).init_page(2)?
  >     const tx = pair.0
  >     const rx = pair.1
  >     defer rx.deinit()
  >     const sent = tx.send(backdrop.root(), 42)
  >     if sent != null { return 1 }
  >     if rx.recv(backdrop.root())? != 42 { return 2 }
  >     return 42
  > }
  > fn main(): i32 {
  >     const r = run()
  >     if @is_error(r) { return 1 }
  >     return r
  > }
  > VAEOF
  $ timeout 60 ../../src/main.exe check forgotten_sender.va 2>&1 | grep -o 'E0501]: `tx` is never finished' | head -1
  E0501]: `tx` is never finished

A user generic must-consume type defined in another module: the
borrow method and its private self helper borrow, the finisher
finishes through a nested field, and forgetting the nested handle
is an error.

  $ cat > arena_lib.va <<'VAEOF'
  > #[must_consume(using = [deinit])]
  > pub fn Arena(T: type): type {
  >     return struct { pub value: T }
  > }
  > fn arena_value(T: type, self: Arena(T)): T {
  >     return self.value
  > }
  > pub fn Arena(T: type).get(self: Arena(T)): T {
  >     return arena_value(T, self)
  > }
  > pub fn Arena(T: type).deinit(self: Arena(T)): void {
  >     _ = self.value
  > }
  > pub fn make_arena(): Arena(i32) {
  >     const a: Arena(i32) = { value: 42 }
  >     return a
  > }
  > VAEOF
  $ cat > arena_main.va <<'VAEOF'
  > const lib = @import("./arena_lib")
  > struct Box {
  >     pub inner: lib.Arena(i32)
  > }
  > fn main(): i32 {
  >     var b = Box { inner: lib.make_arena() }
  >     const n = b.inner.get()
  >     b.inner.deinit()
  >     return n
  > }
  > VAEOF
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run arena_main.va; echo exit=$?
  exit=42

  $ cat > arena_forgotten.va <<'VAEOF'
  > const lib = @import("./arena_lib")
  > struct Box {
  >     pub inner: lib.Arena(i32)
  > }
  > fn main(): i32 {
  >     var b = Box { inner: lib.make_arena() }
  >     const n = b.inner.get()
  >     return n
  > }
  > VAEOF
  $ timeout 60 ../../src/main.exe check arena_forgotten.va 2>&1 | grep -o 'E0501]: `inner` is never finished' | head -1
  E0501]: `inner` is never finished

A generic must-consume wrapper over a must-consume value: the
finisher drops the wrapped value through `@drop_value(T, ...)`,
which is resolved at each concrete specialization. There is no
runtime finisher dispatch: `Arena(List(Record))` finishes the
records in reverse order then returns the list storage,
`Arena(Arena(Record))` recurses, `Arena(i32)` drops nothing, and
a generic helper over `Arena(T)` specializes at its call sites.
All programs below report GPA leaks 0.

  $ cat > arena_specialized.va <<'VAEOF'
  > const collections = @import("collections")
  > const mem = @import("mem")
  > const fmt = @import("fmt")
  > const sync = @import("sync")
  > 
  > #[must_consume(using = [deinit])]
  > struct Record { pub name: collections.String, pub id: i32 }
  > 
  > fn Record.deinit(self: *Record): void {
  >     _ = fmt.println("finish {}", [self.id])
  >     unsafe { self.name.deinit() }
  > }
  > 
  > #[must_consume(using = [deinit])]
  > fn Arena(T: type): type {
  >     return struct { pub value: T }
  > }
  > 
  > fn Arena(T: type).deinit(self: Arena(T)): void {
  >     unsafe { @drop_value(T, self.value) }
  > }
  > 
  > fn finish_arena(T: type, a: Arena(T)): void {
  >     var local = a
  >     local.deinit()
  > }
  > 
  > fn make_record(alloc: mem.Allocator, id: i32): Record {
  >     var nm = collections.String.init(alloc)
  >     _ = nm.push_str("a record name that allocates here")
  >     return Record { name: nm, id: id }
  > }
  > 
  > fn run(): i32 | error {
  >     var state = mem.heap.gpa()
  >     defer {
  >         const leaks = unsafe { state.deinit() }
  >         _ = fmt.println("leaks {}", [leaks])
  >     }
  >     const alloc = state.allocator()
  >     var xs: collections.List(Record) = collections.List(Record).init(alloc)
  >     var r1 = make_record(alloc, 1)
  >     const p1 = xs.push(r1)
  >     if @is_error(p1) { unsafe { r1.deinit() } unsafe { xs.deinit() } return p1.? }
  >     var r2 = make_record(alloc, 2)
  >     const p2 = xs.push(r2)
  >     if @is_error(p2) { unsafe { r2.deinit() } unsafe { xs.deinit() } return p2.? }
  >     var a: Arena(collections.List(Record)) = { value: xs }
  >     a.deinit()
  >     const inner: Arena(Record) = { value: make_record(alloc, 3) }
  >     var outer: Arena(Arena(Record)) = { value: inner }
  >     outer.deinit()
  >     const plain: Arena(i32) = { value: 42 }
  >     finish_arena(i32, plain)
  >     var zero: Arena(collections.List(i32))
  >     zero.deinit()
  >     const m = sync.Mutex(i64).init_page(42)?
  >     var held: Arena(sync.Mutex(i64)) = { value: m }
  >     held.deinit()
  >     return 42
  > }
  > 
  > fn main(): i32 {
  >     const r = run()
  >     if @is_error(r) { return 1 }
  >     return r
  > }
  > VAEOF
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run arena_specialized.va; echo exit=$?
  finish 2
  finish 1
  finish 3
  leaks 0
  exit=42

Discarding the wrapped value instead of dropping it is the
forgotten-value error at the specialization where the value is
must-consume, and finishing a wrapper twice is an error.

  $ cat > arena_discard.va <<'VAEOF'
  > const collections = @import("collections")
  > const mem = @import("mem")
  > #[must_consume(using = [deinit])]
  > fn Arena(T: type): type {
  >     return struct { pub value: T }
  > }
  > fn Arena(T: type).deinit(self: Arena(T)): void {
  >     _ = self.value
  > }
  > fn main(): i32 {
  >     var xs: collections.List(i32) = collections.List(i32).init(mem.heap.page())
  >     var a: Arena(collections.List(i32)) = { value: xs }
  >     a.deinit()
  >     return 42
  > }
  > VAEOF
  $ timeout 60 ../../src/main.exe check arena_discard.va 2>&1 | grep -o 'E0501]: `value` is never finished' | head -1
  E0501]: `value` is never finished

  $ cat > arena_double.va <<'VAEOF'
  > #[must_consume(using = [deinit])]
  > fn Arena(T: type): type {
  >     return struct { pub value: T }
  > }
  > fn Arena(T: type).deinit(self: Arena(T)): void {
  >     unsafe { @drop_value(T, self.value) }
  > }
  > fn main(): i32 {
  >     var a: Arena(i32) = { value: 42 }
  >     a.deinit()
  >     a.deinit()
  >     return 42
  > }
  > VAEOF
  $ timeout 60 ../../src/main.exe check arena_double.va 2>&1 | grep -o 'E0502]: `a` was already finished' | head -1
  E0502]: `a` was already finished

The `mem.heap` arena allocator keeps its own contract beside the
wrapper: containers built on it deinit first, reset may repeat,
deinit finishes the owner exactly once, and resetting while a
container still owes its deinit is the forgotten-value error.

  $ cat > arena_allocator.va <<'VAEOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > const fmt = @import("fmt")
  > fn main(): i32 {
  >     var state = mem.heap.gpa()
  >     defer {
  >         const leaks = unsafe { state.deinit() }
  >         _ = fmt.println("leaks {}", [leaks])
  >     }
  >     const arena_r = mem.heap.arena(state.allocator(), 4096)
  >     if @is_error(arena_r) { return 1 }
  >     var arena = arena_r
  >     var xs: collections.List(i32) = collections.List(i32).init(arena.allocator())
  >     _ = xs.push(42)
  >     unsafe { xs.deinit() }
  >     unsafe { arena.reset() }
  >     unsafe { arena.reset() }
  >     unsafe { arena.deinit() }
  >     return 42
  > }
  > VAEOF
  $ TMPDIR=$PWD timeout 60 ../../src/main.exe run arena_allocator.va; echo exit=$?
  leaks 0
  exit=42

  $ cat > arena_reset_live.va <<'VAEOF'
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn main(): i32 {
  >     var arena_r = mem.heap.arena(mem.heap.page(), 4096)
  >     if @is_error(arena_r) { return 1 }
  >     var arena = arena_r
  >     defer unsafe { arena.deinit() }
  >     var xs: collections.List(i32) = collections.List(i32).init(arena.allocator())
  >     _ = xs.push(42)
  >     unsafe { arena.reset() }
  >     return 42
  > }
  > VAEOF
  $ timeout 60 ../../src/main.exe check arena_reset_live.va 2>&1 | grep -o 'E0501]: `xs` is never finished' | head -1
  E0501]: `xs` is never finished
