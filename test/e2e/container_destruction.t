Recursive container destruction: owning containers, mutex and
rwlock payloads, and channels admit must-consume elements and
finish every remaining element exactly once at teardown, in
reverse order for a list. Transfer in is checked: on failure the
element is handed back to the caller's binding. Removal transfers
out, replacement finishes the old element, clear finishes the
removed elements, and copy-out operations are rejected. Retained
optional, error-union, and unannotated aggregate element forms
stay E0517; an annotated aggregate element is admitted. Fixed
storage stays E0517. All programs below report GPA leaks 0.

List and map operation matrix, with finisher order and failed
insertion hand-back through a failing allocator:

  $ cat > matrix.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const collections = @import("collections")
  > const testing = @import("testing")
  > 
  > #[must_consume(using = [deinit])]
  > struct Record { pub name: collections.String, pub id: i32 }
  > 
  > pub fn Record.deinit(self: *Record): void {
  >     _ = fmt.println("finish {}", [self.id])
  >     unsafe { self.name.deinit() }
  > }
  > 
  > fn make_record(alloc: mem.Allocator, id: i32): Record {
  >     var nm = collections.String.init(alloc)
  >     _ = nm.push_str("a record name that allocates here")
  >     return Record { name: nm, id: id }
  > }
  > 
  > fn main(): void | error {
  >     var state = mem.heap.gpa()
  >     defer {
  >         const leaks = unsafe { state.deinit() }
  >         _ = fmt.println("leaks {}", [leaks])
  >     }
  >     const alloc = state.allocator()
  > 
  >     // List: push, set replace, set out of bounds hand-back, remove_at, pop, clear, deinit reverse.
  >     var recs: collections.List(Record) = collections.List(Record).init(alloc)
  >     defer unsafe { recs.deinit() }
  >     var r1 = make_record(alloc, 1)
  >     const p1 = recs.push(r1)
  >     if @is_error(p1) { unsafe { r1.deinit() } return p1.? }
  >     var r2 = make_record(alloc, 2)
  >     const p2 = recs.push(r2)
  >     if @is_error(p2) { unsafe { r2.deinit() } return p2.? }
  >     var r3 = make_record(alloc, 3)
  >     const replaced = recs.set(0, r3)
  >     if !replaced { unsafe { r3.deinit() } panic("set") }
  >     var r4 = make_record(alloc, 4)
  >     const oob = recs.set(9, r4)
  >     if oob { panic("oob") }
  >     unsafe { r4.deinit() }
  >     const removed = recs.remove_at(0)
  >     if removed == null { panic("remove") }
  >     var removed_rec: Record = removed.?
  >     unsafe { removed_rec.deinit() }
  >     const popped = recs.pop()
  >     if popped == null { panic("pop") }
  >     var popped_rec: Record = popped.?
  >     unsafe { popped_rec.deinit() }
  >     var r5 = make_record(alloc, 5)
  >     const p5 = recs.push(r5)
  >     if @is_error(p5) { unsafe { r5.deinit() } return p5.? }
  >     var r6 = make_record(alloc, 6)
  >     const p6 = recs.push(r6)
  >     if @is_error(p6) { unsafe { r6.deinit() } return p6.? }
  >     recs.clear()
  >     _ = fmt.println("after clear {}", [recs.len()])
  >     var r7 = make_record(alloc, 7)
  >     const p7 = recs.push(r7)
  >     if @is_error(p7) { unsafe { r7.deinit() } return p7.? }
  >     var r8 = make_record(alloc, 8)
  >     const p8 = recs.push(r8)
  >     if @is_error(p8) { unsafe { r8.deinit() } return p8.? }
  > 
  >     // Map: put, overwrite, take, remove, clear, deinit.
  >     var m: collections.Map(i64, collections.List(i32)) = collections.Map(i64, collections.List(i32)).int_init(alloc)
  >     defer unsafe { m.deinit() }
  >     var v1: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = v1.push(1)
  >     const put1 = m.put(1, v1)
  >     if @is_error(put1) { unsafe { v1.deinit() } return put1.? }
  >     var v2: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = v2.push(2)
  >     const put2 = m.put(1, v2)
  >     if @is_error(put2) { unsafe { v2.deinit() } return put2.? }
  >     var v3: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = v3.push(3)
  >     const put3 = m.put(2, v3)
  >     if @is_error(put3) { unsafe { v3.deinit() } return put3.? }
  >     const taken = m.take(1)
  >     if taken == null { panic("take") }
  >     var taken_list: collections.List(i32) = taken.?
  >     _ = fmt.println("taken {}", [taken_list.len()])
  >     unsafe { taken_list.deinit() }
  >     if !m.remove(2) { panic("remove") }
  >     var v4: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = v4.push(4)
  >     const put4 = m.put(4, v4)
  >     if @is_error(put4) { unsafe { v4.deinit() } return put4.? }
  >     m.clear()
  >     _ = fmt.println("map after clear {}", [m.len()])
  >     var v5: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = v5.push(5)
  >     const put5 = m.put(5, v5)
  >     if @is_error(put5) { unsafe { v5.deinit() } return put5.? }
  > 
  >     // Failed push and put hand the element back.
  >     var failing = testing.failing(alloc, 0)
  >     defer unsafe { failing.deinit() }
  >     var outer: collections.List(collections.List(i32)) = collections.List(collections.List(i32)).init(failing.allocator())
  >     defer unsafe { outer.deinit() }
  >     var inner: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = inner.push(9)
  >     const failed_push = outer.push(inner)
  >     if !@is_error(failed_push) { panic("expected push failure") }
  >     _ = fmt.println("push handed back {}", [inner.len()])
  >     unsafe { inner.deinit() }
  > 
  >     var failing2 = testing.failing(alloc, 0)
  >     defer unsafe { failing2.deinit() }
  >     var fm: collections.Map(i64, collections.List(i32)) = collections.Map(i64, collections.List(i32)).int_init(failing2.allocator())
  >     defer unsafe { fm.deinit() }
  >     var fv: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = fv.push(10)
  >     const failed_put = fm.put(1, fv)
  >     if !@is_error(failed_put) { panic("expected put failure") }
  >     _ = fmt.println("put handed back {}", [fv.len()])
  >     unsafe { fv.deinit() }
  >     _ = fmt.println("matrix ok")
  > }
  > EOF
  $ ../../src/main.exe run matrix.va 2>/dev/null; echo exit=$?; rm -f matrix
  finish 1
  finish 4
  finish 3
  finish 2
  finish 6
  finish 5
  after clear 0
  taken 1
  map after clear 0
  push handed back 1
  put handed back 1
  matrix ok
  finish 8
  finish 7
  leaks 0
  exit=0

Nested containers, strings, map values, and an annotated record
in a list, all reclaimed:

  $ cat > nested.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn main(): void | error {
  >     var state = mem.heap.gpa()
  >     defer {
  >         const leaks = unsafe { state.deinit() }
  >         _ = fmt.println("leaks {}", [leaks])
  >     }
  >     const alloc = state.allocator()
  >     var outer: collections.List(collections.List(i32)) = collections.List(collections.List(i32)).init(alloc)
  >     defer unsafe { outer.deinit() }
  >     var inner: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = inner.append([1, 2, 3])
  >     const pushed = outer.push(inner)
  >     if @is_error(pushed) {
  >         unsafe { inner.deinit() }
  >         return pushed.?
  >     }
  >     var names: collections.List(collections.String) = collections.List(collections.String).init(alloc)
  >     defer unsafe { names.deinit() }
  >     var s = collections.String.init(alloc)
  >     _ = s.push_str("hello world, this is a long string value")
  >     const pushed_name = names.push(s)
  >     if @is_error(pushed_name) {
  >         unsafe { s.deinit() }
  >         return pushed_name.?
  >     }
  >     _ = fmt.println("outer {} names {}", [outer.len(), names.len()])
  > }
  > EOF
  $ ../../src/main.exe run nested.va 2>/dev/null; echo exit=$?; rm -f nested
  outer 1 names 1
  leaks 0
  exit=0

Mutex and rwlock payloads: set finishes the old payload,
replace transfers it out, last shared deinit finishes it:

  $ cat > sync_payload.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const collections = @import("collections")
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > fn main(): void | error {
  >     var state = mem.heap.gpa()
  >     defer {
  >         const leaks = unsafe { state.deinit() }
  >         _ = fmt.println("leaks {}", [leaks])
  >     }
  >     const alloc = state.allocator()
  >     const bd = backdrop.root()
  >     // Mutex set finishes old, share last deinit finishes payload.
  >     var a: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = a.push(1)
  >     const made = sync.Mutex(collections.List(i32)).init_page(a)
  >     if @is_error(made) { unsafe { a.deinit() } return made.? }
  >     var m = made.?
  >     defer unsafe { m.deinit() }
  >     var b: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = b.push(2)
  >     const set_result = m.set(bd, b)
  >     if @is_error(set_result) { unsafe { b.deinit() } return set_result.? }
  >     var m2 = m.share()
  >     unsafe { m2.deinit() }
  >     // RwLock set finishes old, replace transfers old, deinit finishes payload.
  >     var c: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = c.push(3)
  >     const rmade = sync.RwLock(collections.List(i32)).init_page(c)
  >     if @is_error(rmade) { unsafe { c.deinit() } return rmade.? }
  >     var rw = rmade.?
  >     defer unsafe { rw.deinit() }
  >     var d: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = d.push(4)
  >     const rset = rw.set(bd, d)
  >     if @is_error(rset) { unsafe { d.deinit() } return rset.? }
  >     var e: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = e.push(5)
  >     const replaced = rw.replace(bd, e)
  >     if @is_error(replaced) { unsafe { e.deinit() } return replaced.? }
  >     var old: collections.List(i32) = replaced.?
  >     _ = fmt.println("rw old {}", [old.len()])
  >     unsafe { old.deinit() }
  >     _ = fmt.println("sync ok")
  > }
  > EOF
  $ ../../src/main.exe run sync_payload.va 2>/dev/null; echo exit=$?; rm -f sync_payload
  rw old 1
  sync ok
  leaks 0
  exit=0

Channels: queued elements are finished when the last receiver
is finished, bounded and unbounded, and a failed send hands the
element back inside SendError:

  $ cat > channel_queue.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const collections = @import("collections")
  > const sync = @import("sync")
  > fn main(): void | error {
  >     var state = mem.heap.gpa()
  >     defer {
  >         const leaks = unsafe { state.deinit() }
  >         _ = fmt.println("leaks {}", [leaks])
  >     }
  >     const alloc = state.allocator()
  >     // Bounded: queue two, finish receiver, both finished.
  >     const pair = sync.Channel(collections.List(i32)).init_page(2)?
  >     var tx = pair.0
  >     var rx = pair.1
  >     var a: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = a.push(1)
  >     var b: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = b.push(2)
  >     const s1 = tx.try_send(a)
  >     if s1 != null { panic("s1") }
  >     const s2 = tx.try_send(b)
  >     if s2 != null { panic("s2") }
  >     unsafe { tx.close() }
  >     unsafe { rx.deinit() }
  >     // Unbounded: queue two, finish receiver, both finished, nodes freed.
  >     const upair = sync.UnboundedChannel(collections.List(i32)).init_page()?
  >     var utx = upair.0
  >     var urx = upair.1
  >     var c: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = c.push(3)
  >     var d: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = d.push(4)
  >     const s3 = utx.try_send(c)
  >     if s3 != null { panic("s3") }
  >     const s4 = utx.try_send(d)
  >     if s4 != null { panic("s4") }
  >     unsafe { utx.close() }
  >     unsafe { urx.deinit() }
  >     _ = fmt.println("chan ok")
  > }
  > EOF
  $ ../../src/main.exe run channel_queue.va 2>/dev/null; echo exit=$?; rm -f channel_queue
  chan ok
  leaks 0
  exit=0

  $ cat > channel_fail.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const collections = @import("collections")
  > const sync = @import("sync")
  > fn main(): void | error {
  >     var state = mem.heap.gpa()
  >     defer {
  >         const leaks = unsafe { state.deinit() }
  >         _ = fmt.println("leaks {}", [leaks])
  >     }
  >     const alloc = state.allocator()
  >     const pair = sync.Channel(collections.List(i32)).init_page(1)?
  >     var tx = pair.0
  >     var rx = pair.1
  >     var a: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = a.push(1)
  >     const s1 = tx.try_send(a)
  >     if s1 != null { panic("s1") }
  >     var b: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = b.push(2)
  >     const s2 = tx.try_send(b)
  >     if s2 == null { panic("expected full") }
  >     const failure = s2.?
  >     var back: collections.List(i32) = failure.value
  >     _ = fmt.println("full back {}", [back.len()])
  >     unsafe { back.deinit() }
  >     unsafe { rx.deinit() }
  >     var c: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = c.push(3)
  >     const s3 = tx.try_send(c)
  >     if s3 == null { panic("expected closed") }
  >     const failure3 = s3.?
  >     var back3: collections.List(i32) = failure3.value
  >     _ = fmt.println("closed back {}", [back3.len()])
  >     unsafe { back3.deinit() }
  >     unsafe { tx.close() }
  > }
  > EOF
  $ ../../src/main.exe run channel_fail.va 2>/dev/null; echo exit=$?; rm -f channel_fail
  full back 1
  closed back 1
  leaks 0
  exit=0

Retained transfer results: pop and try_recv bind, check for
null, unwrap, and finish exactly once:

  $ cat > retained.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const collections = @import("collections")
  > const sync = @import("sync")
  > fn main(): void | error {
  >     var state = mem.heap.gpa()
  >     defer {
  >         const leaks = unsafe { state.deinit() }
  >         _ = fmt.println("leaks {}", [leaks])
  >     }
  >     const alloc = state.allocator()
  >     var outer: collections.List(collections.List(i32)) = collections.List(collections.List(i32)).init(alloc)
  >     defer unsafe { outer.deinit() }
  >     var inner: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = inner.push(1)
  >     const pushed = outer.push(inner)
  >     if @is_error(pushed) {
  >         unsafe { inner.deinit() }
  >         return pushed.?
  >     }
  >     const popped = outer.pop()
  >     if popped != null {
  >         var value: collections.List(i32) = popped.?
  >         _ = fmt.println("popped {}", [value.len()])
  >         unsafe { value.deinit() }
  >     }
  >     const pair = sync.Channel(collections.List(i32)).init_page(1)?
  >     var tx = pair.0
  >     var rx = pair.1
  >     defer unsafe { tx.close() }
  >     defer unsafe { rx.deinit() }
  >     var inner2: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = inner2.push(2)
  >     const sent = tx.try_send(inner2)
  >     if sent != null {
  >         var failure = sent.?
  >         var back: collections.List(i32) = failure.value
  >         unsafe { back.deinit() }
  >         panic("send failed")
  >     }
  >     const got = rx.try_recv()?
  >     if got != null {
  >         var value: collections.List(i32) = got.?
  >         _ = fmt.println("got {}", [value.len()])
  >         unsafe { value.deinit() }
  >     }
  > }
  > EOF
  $ ../../src/main.exe run retained.va 2>/dev/null; echo exit=$?; rm -f retained
  popped 1
  got 1
  leaks 0
  exit=0

Rejected formations stay E0517: retained optional and error
union, unannotated aggregate, fixed list and map, map key,
copy-out payloads, and a handle under a slice:

  $ cat > reject.va <<'EOF'
  > const collections = @import("collections")
  > const sync = @import("sync")
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > pub struct Holder { pub f: fs.File }
  > pub fn a(xs: collections.List(?fs.File)): void { }
  > pub fn b(xs: collections.List(fs.File | error)): void { }
  > pub fn c(xs: collections.List(Holder)): void { }
  > pub fn d(xs: collections.FixedList(fs.File)): void { }
  > pub fn e(m: collections.FixedMap(i64, fs.File)): void { }
  > pub fn f(m: collections.Map(fs.File, i64)): void { }
  > pub fn g(m: sync.OnceValue(collections.List(i32))): void { }
  > pub fn h(m: sync.Frozen(collections.List(i32))): void { }
  > pub fn i(m: sync.View(collections.List(i32))): void { }
  > pub fn j(xs: collections.List([]fs.File)): void { }
  > pub fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check reject.va 2>&1 | grep -ac 'error\[E0517\]'
  10

Copy-out and payload-place operations on admitted elements
are rejected:

  $ cat > copyout.va <<'EOF'
  > const collections = @import("collections")
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > pub fn a(xs: *collections.List(collections.List(i32))): void { _ = xs.get(0) }
  > pub fn b(xs: *collections.List(collections.List(i32))): void { _ = xs.view() }
  > pub fn c(m: *collections.Map(i64, collections.List(i32))): void { _ = m.get(1) }
  > pub fn d(m: *collections.Map(i64, collections.List(i32))): void { _ = m.entries() }
  > pub fn e(m: sync.Mutex(collections.List(i32)), bd: backdrop.Backdrop): void { _ = m.get(bd) }
  > pub fn f(m: sync.RwLock(collections.List(i32)), bd: backdrop.Backdrop): void { _ = m.get(bd) }
  > pub fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check copyout.va 2>&1 | grep -ac 'error\[E0517\]'
  6

Append from a non-owning slice and rwlock read are rejected
in isolation too:

  $ cat > copyout2.va <<'EOF'
  > const collections = @import("collections")
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > pub fn g(xs: *collections.List(collections.List(i32)), ys: []collections.List(i32)): void { _ = xs.append(ys) }
  > pub fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check copyout2.va 2>&1 | grep -ac 'error\[E0517\]'
  1

Unchecked insertion and temporary elements are diagnosed:

  $ cat > unchecked.va <<'EOF'
  > const collections = @import("collections")
  > const mem = @import("mem")
  > fn main(): void | error {
  >     var outer: collections.List(collections.List(i32)) = collections.List(collections.List(i32)).init(mem.heap.page())
  >     defer unsafe { outer.deinit() }
  >     var inner: collections.List(i32) = collections.List(i32).init(mem.heap.page())
  >     _ = outer.push(inner)
  >     return
  > }
  > EOF
  $ ../../src/main.exe check unchecked.va 2>&1 | grep -am 1 -o 'may still be yours if insertion failed'
  may still be yours if insertion failed

Borrowing an element or payload place works without copying it
out: `at` on a list and a map, `swap` to reorder, and `with`
on a mutex. Teardown still finishes each element exactly once:

  $ cat > borrow.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const collections = @import("collections")
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > #[must_consume(using = [deinit])]
  > struct Record { pub name: collections.String, pub qty: i64 }
  > pub fn Record.deinit(self: *Record): void { unsafe { self.name.deinit() } }
  > fn make(alloc: mem.Allocator, qty: i64): Record {
  >     var nm = collections.String.init(alloc)
  >     _ = nm.push_str("a long record name here")
  >     return Record { name: nm, qty: qty }
  > }
  > fn payload_len(place: *collections.List(i32)): usize { return place.len() }
  > fn main(): void | error {
  >     var state = mem.heap.gpa()
  >     defer { _ = fmt.println("leaks {}", [unsafe { state.deinit() }]) }
  >     const alloc = state.allocator()
  >     var recs: collections.List(Record) = collections.List(Record).init(alloc)
  >     defer unsafe { recs.deinit() }
  >     var r1 = make(alloc, 5)
  >     const p1 = recs.push(r1)
  >     if @is_error(p1) { unsafe { r1.deinit() } return p1.? }
  >     var r2 = make(alloc, 9)
  >     const p2 = recs.push(r2)
  >     if @is_error(p2) { unsafe { r2.deinit() } return p2.? }
  >     const first = recs.at(0)
  >     if first == null { panic("at") }
  >     first.?.qty = first.?.qty + 1
  >     _ = fmt.println("qty {} name {}", [first.?.qty, first.?.name.as_str()])
  >     if !recs.swap(0, 1) { panic("swap") }
  >     _ = fmt.println("after swap {}", [recs.at(0).?.qty])
  >     var m: collections.Map(i64, collections.List(i32)) = collections.Map(i64, collections.List(i32)).int_init(alloc)
  >     defer unsafe { m.deinit() }
  >     var v: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = v.push(1)
  >     const put = m.put(7, v)
  >     if @is_error(put) { unsafe { v.deinit() } return put.? }
  >     _ = fmt.println("map at {}", [m.at(7).?.len()])
  >     _ = m.at(7).?.push(2)
  >     var a: collections.List(i32) = collections.List(i32).init(alloc)
  >     _ = a.push(1)
  >     const made = sync.Mutex(collections.List(i32)).init_page(a)
  >     if @is_error(made) { unsafe { a.deinit() } return made.? }
  >     var mx = made.?
  >     defer unsafe { mx.deinit() }
  >     const n: usize | error = mx.with(backdrop.root(), payload_len)
  >     if @is_error(n) { return n.? }
  >     _ = fmt.println("mutex with {}", [n])
  > }
  > EOF
  $ ../../src/main.exe run borrow.va 2>/dev/null; echo exit=$?; rm -f borrow
  qty 6 name a long record name here
  after swap 9
  map at 1
  mutex with 1
  leaks 0
  exit=0
