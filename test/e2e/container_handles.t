Must-consume handles in containers: forming a list, map, entry, or
sync payload type whose element, key, value, or payload contains a
must-consume handle at any depth is error E0517, because the
container cannot preserve the obligation to finish each handle
exactly once. Channel formations are rejected only for files and
child processes, which would be discarded queued; a queued
CancelSource is finished when dropped and stays legal. Generic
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
  13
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
  5
  $ ../../src/main.exe check map_matrix.va 2>&1 | grep -am 1 -o 'finish each `process.Child` value exactly once'
  finish each `process.Child` value exactly once
  $ ../../src/main.exe check map_matrix.va 2>&1 | grep -am 1 -o 'finish each `backdrop.OwnedBackdrop` key exactly once'
  finish each `backdrop.OwnedBackdrop` key exactly once

Sync payload and channel formations. The channel of cancel sources
in the same file is not rejected:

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
  11
  $ ../../src/main.exe check sync_matrix.va 2>&1 | grep -ac 'error\[E0501\]' || true
  0

File formations across container kinds:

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
  $ ../../src/main.exe check file_matrix.va 2>&1 | grep -ac 'error\[E0517\]'
  4
  $ ../../src/main.exe check file_matrix.va 2>&1 | grep -am 1 -o '`collections.List(fs.File)` is not supported yet'
  `collections.List(fs.File)` is not supported yet

A generic wrapper definition is accepted; the concrete instantiation
is rejected at the wrapper call site. The same wrapper instantiated
with plain data is accepted:

  $ cat > wrapper.va <<'EOF'
  > const collections = @import("collections")
  > const backdrop = @import("backdrop")
  > fn make(T: type): collections.List(T) { unreachable }
  > pub fn main(): i32 {
  >     var xs = make(backdrop.CancelSource)
  >     _ = xs
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check wrapper.va 2>&1 | grep -ac 'error\[E0517\]'
  1
  $ ../../src/main.exe check wrapper.va 2>&1 | grep -aA 2 'error\[E0517\]' | grep -ac 'wrapper.va:5'
  1
  $ cat > wrapper_ok.va <<'EOF'
  > const collections = @import("collections")
  > fn store(T: type, xs: collections.List(T)): void { }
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
  > pub fn f(xs: List(backdrop.CancelSource)): void { }
  > pub fn main(): i32 {
  >     unsafe {
  >         var xs: collections.List(backdrop.OwnedBackdrop)
  >         _ = xs
  >     }
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check unsafe_reexport.va 2>&1 | grep -ac 'error\[E0517\]'
  2

Imported holder and alias element types are seen through:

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
  2

Push and put on a rejected container report the formation once,
with no generic-body cascade:

  $ cat > push_put.va <<'EOF'
  > const collections = @import("collections")
  > const backdrop = @import("backdrop")
  > pub fn f(xs: collections.List(backdrop.CancelSource), src: backdrop.CancelSource): void | error {
  >     xs.push(src)?
  >     return
  > }
  > pub fn g(m: collections.Map(i64, backdrop.CancelSource), src: backdrop.CancelSource): void | error {
  >     m.put(1, src)?
  >     return
  > }
  > pub fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check push_put.va 2>&1 | grep -ac 'error\[E0517\]'
  2
  $ ../../src/main.exe check push_put.va 2>&1 | grep -ac 'error\[E0501\]' || true
  0

The annotated constructor form reports E0517 once, with no
identity mismatch and no generic-body cascade:

  $ cat > annotated.va <<'EOF'
  > const collections = @import("collections")
  > const backdrop = @import("backdrop")
  > pub fn main(): i32 {
  >     var buf: [4]backdrop.CancelSource
  >     var xs: collections.List(backdrop.CancelSource) = collections.List(backdrop.CancelSource).on_buf(buf[0..4])
  >     unsafe { xs.deinit() }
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
  > pub fn a(_xs: collections.List(i64)): void { }
  > pub fn b(_xs: collections.List(str)): void { }
  > pub fn c(_xs: collections.List(Holder)): void { }
  > pub fn d(_m: collections.Map(str, i64)): void { }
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
  E0517: This container cannot preserve the obligation to finish each handle it holds exactly once, so a handle inside it could be forgotten or copied out and finished twice. Keep each handle in its own named binding, or in a struct or tuple with a named field for each handle, and finish each one explicitly.
