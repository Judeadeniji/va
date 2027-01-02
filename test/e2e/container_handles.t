Must-consume handles in containers: an owning list, map value, sync
payload, or channel element that is itself a must-consume handle
with a receiver-only finisher is admitted, and teardown finishes
every remaining element exactly once. Error E0517 rejects the forms
teardown cannot finish: a handle retained in an optional or error
union, an unannotated aggregate containing a handle, a handle under
a slice, a must-consume map key, and copy-out payloads. Generic
definitions are accepted and the check fires at the concrete
instantiation. No rejected program also reports the accidental
generic-body E0501.

List formations, in parameter, return, struct field, alias, tuple,
nested, and slice-element positions:

  $ cat > list_matrix.va <<'EOF'
  > const collections = @import("collections")
  > const backdrop = @import("backdrop")
  > const process = @import("process")
  > const thread = @import("thread")
  > pub struct Holder { pub src: backdrop.CancelSource }
  > pub type Maybe = ?backdrop.CancelSource
  > const Src = backdrop.CancelSource
  > pub struct Bag { pub xs: collections.List(backdrop.CancelSource) }
  > pub fn a(xs: collections.List(backdrop.CancelSource)): void { }
  > pub fn b(xs: collections.List(backdrop.OwnedBackdrop)): void { }
  > pub fn c(xs: collections.List(process.Child)): void { }
  > pub fn d(xs: collections.List(thread.JoinHandle(i64))): void { }
  > pub fn e(xs: collections.List(Holder)): void { }
  > pub fn f(xs: collections.List(Maybe)): void { }
  > pub fn g(xs: collections.List(Src)): void { }
  > pub fn h(xs: collections.List([backdrop.CancelSource, i32])): void { }
  > pub fn i(xs: collections.List([]backdrop.CancelSource)): void { }
  > pub fn j(): collections.List(backdrop.CancelSource) { unreachable }
  > pub fn k(xs: collections.List(collections.List(backdrop.CancelSource))): void { }
  > pub fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check list_matrix.va 2>&1 | grep -ac 'error\[E0517\]'
  5
  $ ../../src/main.exe check list_matrix.va 2>&1 | grep -ac 'error\[E0501\]' || true
  0
  $ ../../src/main.exe check list_matrix.va 2>&1 | grep -am 1 -o '`Holder` contains `backdrop.CancelSource`'
  `Holder` contains `backdrop.CancelSource`

Map and entry formations, key and value:

  $ cat > map_matrix.va <<'EOF'
  > const collections = @import("collections")
  > const backdrop = @import("backdrop")
  > const process = @import("process")
  > pub struct Holder { pub child: process.Child }
  > pub fn a(m: collections.Map(i64, process.Child)): void { }
  > pub fn b(m: collections.Map(backdrop.OwnedBackdrop, i64)): void { }
  > pub fn c(m: collections.Map(str, Holder)): void { }
  > pub fn d(e: collections.Entry(i64, process.Child)): void { }
  > pub fn e(e: collections.Entry(backdrop.CancelSource, i64)): void { }
  > pub fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check map_matrix.va 2>&1 | grep -ac 'error\[E0517\]'
  3
  $ ../../src/main.exe check map_matrix.va 2>&1 | grep -am 1 -o 'unannotated aggregate containing a handle'
  unannotated aggregate containing a handle
  $ ../../src/main.exe check map_matrix.va 2>&1 | grep -am 1 -o 'finish each `backdrop.OwnedBackdrop` key exactly once'
  finish each `backdrop.OwnedBackdrop` key exactly once

Sync payload and channel formations. Mutex, RwLock, and channel
payloads that are handles are admitted; copy-out payloads and an
unannotated aggregate channel element are rejected:

  $ cat > sync_matrix.va <<'EOF'
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > const process = @import("process")
  > pub struct Holder { pub child: process.Child }
  > pub fn a(m: sync.Mutex(process.Child)): void { }
  > pub fn b(m: sync.RwLock(process.Child)): void { }
  > pub fn c(m: sync.OnceValue(backdrop.CancelSource)): void { }
  > pub fn d(m: sync.Frozen(backdrop.CancelSource)): void { }
  > pub fn e(m: sync.View(backdrop.CancelSource)): void { }
  > pub fn f(m: sync.Channel(process.Child)): void { }
  > pub fn g(m: sync.UnboundedChannel(process.Child)): void { }
  > pub fn h(m: sync.Sender(process.Child)): void { }
  > pub fn i(m: sync.Receiver(process.Child)): void { }
  > pub fn j(m: sync.SendError(process.Child)): void { }
  > pub fn k(m: sync.Channel(Holder)): void { }
  > pub fn ok(m: sync.Channel(backdrop.CancelSource)): void { }
  > pub fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check sync_matrix.va 2>&1 | grep -ac 'error\[E0517\]'
  4
  $ ../../src/main.exe check sync_matrix.va 2>&1 | grep -ac 'error\[E0501\]' || true
  0

File formations across container kinds are admitted; teardown
closes each remaining file exactly once:

  $ cat > file_matrix.va <<'EOF'
  > const collections = @import("collections")
  > const sync = @import("sync")
  > const fs = @import("fs")
  > pub fn a(xs: collections.List(fs.File)): void { }
  > pub fn b(m: collections.Map(i64, fs.File)): void { }
  > pub fn c(m: sync.Mutex(fs.File)): void { }
  > pub fn d(m: sync.Channel(fs.File)): void { }
  > pub fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check file_matrix.va 2>&1 | grep -ac 'error\[E0517\]' || true
  0

A generic wrapper definition is accepted; the concrete instantiation
is rejected at the wrapper call site. The same wrapper instantiated
with plain data is accepted:

  $ cat > wrapper.va <<'EOF'
  > const collections = @import("collections")
  > const backdrop = @import("backdrop")
  > pub struct Holder { pub src: backdrop.CancelSource }
  > fn make(T: type): collections.List(T) { unreachable }
  > pub fn main(): i32 {
  >     var xs = make(Holder)
  >     _ = xs
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check wrapper.va 2>&1 | grep -ac 'error\[E0517\]'
  1
  $ ../../src/main.exe check wrapper.va 2>&1 | grep -aA 2 'error\[E0517\]' | grep -ac 'wrapper.va:6'
  1
  $ cat > wrapper_ok.va <<'EOF'
  > const collections = @import("collections")
  > fn store(T: type, xs: collections.List(T)): void { var local = xs
  >     unsafe { local.deinit() } }
  > pub fn f(xs: collections.List(i64)): void {
  >     store(i64, xs)
  >     return
  > }
  > pub fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check wrapper_ok.va; echo exit=$?
  exit=0

Formation inside an unsafe block is still rejected, and a
re-exported container name is still the same container:

  $ cat > unsafe_reexport.va <<'EOF'
  > const collections = @import("collections")
  > const backdrop = @import("backdrop")
  > const List = collections.List
  > pub struct Holder { pub src: backdrop.CancelSource }
  > pub fn f(xs: List(Holder)): void { }
  > pub fn main(): i32 {
  >     unsafe {
  >         var xs: collections.FixedList(backdrop.OwnedBackdrop)
  >         _ = xs
  >     }
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check unsafe_reexport.va 2>&1 | grep -ac 'error\[E0517\]'
  2

Imported holder element types are seen through and rejected; an
imported alias for a handle is admitted as the handle itself:

  $ cat > holder_lib.va <<'EOF'
  > const backdrop = @import("backdrop")
  > pub struct Holder { pub src: backdrop.CancelSource }
  > pub const Src = backdrop.CancelSource
  > EOF
  $ cat > imported.va <<'EOF'
  > const collections = @import("collections")
  > const lib = @import("./holder_lib")
  > pub fn a(xs: collections.List(lib.Holder)): void { }
  > pub fn b(xs: collections.List(lib.Src)): void { }
  > pub fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check imported.va 2>&1 | grep -ac 'error\[E0517\]'
  1

Push and put transfer a handle in. The result must be checked:
on failure the element is handed back to the caller's binding and
is still the caller's to finish exactly once:

  $ cat > push_put.va <<'EOF'
  > const collections = @import("collections")
  > const backdrop = @import("backdrop")
  > pub fn f(xs: collections.List(backdrop.CancelSource), src: backdrop.CancelSource): void | error {
  >     var local = xs
  >     defer unsafe { local.deinit() }
  >     const pushed = local.push(src)
  >     if @is_error(pushed) {
  >         src.close()
  >         return pushed.?
  >     }
  >     return
  > }
  > pub fn g(m: collections.Map(i64, backdrop.CancelSource), src: backdrop.CancelSource): void | error {
  >     var local = m
  >     defer unsafe { local.deinit() }
  >     const put = local.put(1, src)
  >     if @is_error(put) {
  >         src.close()
  >         return put.?
  >     }
  >     return
  > }
  > pub fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check push_put.va 2>&1 | grep -ac 'error\[E0517\]' || true
  0
  $ ../../src/main.exe check push_put.va 2>&1 | grep -ac 'error\[E0501\]' || true
  0

The annotated constructor form reports E0517 once, with no
identity mismatch and no generic-body cascade:

  $ cat > annotated.va <<'EOF'
  > const collections = @import("collections")
  > const backdrop = @import("backdrop")
  > pub fn main(): i32 {
  >     var buf: [4]backdrop.CancelSource
  >     var xs: collections.FixedList(backdrop.CancelSource) = collections.FixedList(backdrop.CancelSource).on_buf(buf[0..4])
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check annotated.va 2>&1 | grep -ac 'error\[E0517\]'
  1
  $ ../../src/main.exe check annotated.va 2>&1 | grep -ac 'error\[E0501\]' || true
  0
  $ ../../src/main.exe check annotated.va 2>&1 | grep -ac 'type mismatch' || true
  0

Positive controls: plain element types, a plain holder, named
bindings, and a tuple of handles extracted and finished:

  $ cat > positive.va <<'EOF'
  > const collections = @import("collections")
  > const backdrop = @import("backdrop")
  > pub struct Holder { pub n: i64 }
  > pub fn a(xs: collections.List(i64)): void { var local = xs
  >     unsafe { local.deinit() } }
  > pub fn b(xs: collections.List(str)): void { var local = xs
  >     unsafe { local.deinit() } }
  > pub fn c(xs: collections.List(Holder)): void { var local = xs
  >     unsafe { local.deinit() } }
  > pub fn d(m: collections.Map(str, i64)): void { var local = m
  >     unsafe { local.deinit() } }
  > pub fn e(first: backdrop.CancelSource, second: backdrop.CancelSource): void {
  >     first.close()
  >     second.close()
  >     return
  > }
  > pub fn f(pair: [backdrop.OwnedBackdrop, backdrop.CancelSource]): void {
  >     pair.1.close()
  >     pair.0.close()
  >     return
  > }
  > pub fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check positive.va; echo exit=$?
  exit=0

The explanation names the fix without internal identifiers:

  $ ../../src/main.exe explain E0517
  E0517
  E0517: This container form cannot preserve the obligation to finish each handle it holds exactly once. An owning container, mutex, rwlock, or channel admits a must-consume element with a receiver-only finisher and finishes every remaining element at teardown. A handle retained in an optional or error union, an unannotated aggregate containing a handle, a handle under a slice, a must-consume map key, a handle in fixed storage, and a handle payload that is copied out on read stay rejected, as do operations that copy an admitted element out while the container keeps it. Store the handle itself as the element, annotate the aggregate with a finisher, or keep each handle in its own named binding and finish it explicitly.

Aggregates containing a must-consume handle move as a whole. Copying
a struct, tuple, optional, or union that contains a handle moves the
obligation, so using the original afterwards is E0502. This covers
join handles, sync handles, cancel sources, files, and children.
Copying a handle out of slice storage is E0518. Moving once, reading
plain fields first, and borrowing a handle inside an aggregate more
than once stay legal:

  $ cat > agg_copy.va <<'EOF'
  > const thread = @import("thread")
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > const fs = @import("fs")
  > const process = @import("process")
  > const mem = @import("mem")
  > struct JBox { h: thread.JoinHandle(i32) }
  > struct SBox { o: sync.Once }
  > struct CBox { s: backdrop.CancelSource }
  > struct FBox { f: fs.File }
  > struct PBox { c: process.Child }
  > fn main(): void | error {
  >     var a = JBox { h: thread.spawn(fn(): i32 { return 1 }) }
  >     var b = a
  >     _ = b.h.join()
  >     _ = a.h.join()
  >     return
  > }
  > EOF
  $ ../../src/main.exe check agg_copy.va 2>&1 | grep -ac 'error\[E0502\]'
  1
  $ cat > agg_matrix.va <<'EOF'
  > const thread = @import("thread")
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > const fs = @import("fs")
  > const process = @import("process")
  > const mem = @import("mem")
  > struct SBox { o: sync.Once }
  > struct CBox { s: backdrop.CancelSource }
  > struct FBox { f: fs.File }
  > struct PBox { c: process.Child }
  > fn tuple_copy(): void {
  >     var a = [thread.spawn(fn(): i32 { return 1 }), 1]
  >     var b = a
  >     _ = b.0.join()
  >     _ = a.0.join()
  >     return
  > }
  > fn optional_copy(): void {
  >     var a: ?thread.JoinHandle(i32) = thread.spawn(fn(): i32 { return 1 })
  >     var b = a
  >     _ = b.?.join()
  >     _ = a.?.join()
  >     return
  > }
  > fn union_copy(): void {
  >     var a: thread.JoinHandle(i32) | i32 = thread.spawn(fn(): i32 { return 1 })
  >     var b = a
  >     switch b {
  >         case thread.JoinHandle(i32) => |h| { _ = h.join() }
  >         case i32 => |n| { _ = n }
  >     }
  >     switch a {
  >         case thread.JoinHandle(i32) => |h| { _ = h.join() }
  >         case i32 => |n| { _ = n }
  >     }
  >     return
  > }
  > fn sync_copy(): void | error {
  >     var a = SBox { o: sync.Once.init_page()? }
  >     var b = a
  >     b.o.deinit()
  >     a.o.deinit()
  >     return
  > }
  > fn cancel_copy(): void | error {
  >     var storage: [512]u8
  >     var fixed = mem.heap.fixed(storage[0..512])
  >     defer unsafe { fixed.deinit() }
  >     const pair = backdrop.with_cancel(fixed.allocator())?
  >     pair.0.close()
  >     var a = CBox { s: pair.1 }
  >     var b = a
  >     b.s.close()
  >     a.s.close()
  >     return
  > }
  > fn file_copy(): void | error {
  >     var a = FBox { f: fs.open(backdrop.root(), "agg_matrix.va")? }
  >     var b = a
  >     b.f.close()?
  >     a.f.close()?
  >     return
  > }
  > fn child_copy(): void | error {
  >     var args: [0]str
  >     var a = PBox { c: process.spawn(backdrop.root(), "/bin/true", args[0..0])? }
  >     var b = a
  >     const o1 = process.wait(backdrop.root(), b.c)?
  >     switch o1 {
  >         case process.WaitOutcome.Exited => |code| { _ = code }
  >         case process.WaitOutcome.Cancelled => |again| { _ = again.kill(9) }
  >         case process.WaitOutcome.DeadlineExceeded => |again| { _ = again.kill(9) }
  >     }
  >     const o2 = process.wait(backdrop.root(), a.c)?
  >     switch o2 {
  >         case process.WaitOutcome.Exited => |code| { _ = code }
  >         case process.WaitOutcome.Cancelled => |again| { _ = again.kill(9) }
  >         case process.WaitOutcome.DeadlineExceeded => |again| { _ = again.kill(9) }
  >     }
  >     return
  > }
  > fn slice_copy(s: []thread.JoinHandle(i32)): void {
  >     var h = s[0]
  >     _ = h.join()
  >     return
  > }
  > fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check agg_matrix.va 2>&1 | grep -ac 'error\[E0502\]'
  9
  $ ../../src/main.exe check agg_matrix.va 2>&1 | grep -ac 'error\[E0518\]'
  1
  $ cat > agg_move.va <<'EOF'
  > const thread = @import("thread")
  > const backdrop = @import("backdrop")
  > const mem = @import("mem")
  > struct JBox { h: thread.JoinHandle(i32), n: i32 }
  > struct CBox { s: backdrop.CancelSource }
  > pub fn borrow_cancel(): void | error {
  >     var storage: [512]u8
  >     var fixed = mem.heap.fixed(storage[0..512])
  >     defer unsafe { fixed.deinit() }
  >     const pair = backdrop.with_cancel(fixed.allocator())?
  >     pair.0.close()
  >     var c = CBox { s: pair.1 }
  >     c.s.cancel()
  >     c.s.cancel()
  >     c.s.close()
  >     return
  > }
  > fn main(): i32 {
  >     var a = JBox { h: thread.spawn(fn(): i32 { return 42 }), n: 1 }
  >     const n = a.n
  >     var b = a
  >     const r = b.h.join()
  >     return if (@is_error(r)) { 0 } else { r + n - 1 }
  > }
  > EOF
  $ ../../src/main.exe run agg_move.va; echo exit=$?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> agg_move.va:16:5
     |
  16 |     return
     |     ^^^^^^
  warning[W0022]: `a` is declared with `var` but never changed; use `const` so readers know it stays put
     --> agg_move.va:19:9
     |
  19 |     var a = JBox { h: thread.spawn(fn(): i32 { return 42 }), n: 1 }
     |         ^
  exit=42

A forgotten aggregate holding a handle is E0501:

  $ cat > agg_forgotten.va <<'EOF'
  > const thread = @import("thread")
  > struct JBox { h: thread.JoinHandle(i32) }
  > fn main(): i32 {
  >     var a = JBox { h: thread.spawn(fn(): i32 { return 1 }) }
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check agg_forgotten.va 2>&1 | grep -ac 'error\[E0501\]'
  1
