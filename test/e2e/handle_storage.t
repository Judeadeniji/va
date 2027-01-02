Resource handles (fs.File and process.Child) cross threads by
spawn argument and by spawn or scope-child capture, because
generated cleanup finishes each handle exactly once if starting
the child fails (see spawn_cleanup.t). They cannot be retained in
storage that cannot preserve the obligation to finish each handle
exactly once: child return values, retained optional and
error-union bindings, heap slice and pointer storage (including
the allocation that creates it), and aggregates wrapping a handle
in an optional or error union are error E0518, including inside
unsafe. Channel elements are admitted and queued elements are
finished when the last receiver is finished. Transient
fallible returns with immediate ? or switch extraction, handing a
child back through a WaitOutcome-style payload, by-value transfer,
and a struct field finished through the struct keep working.

Thread crossing in one file: argument, capture, scope capture,
child capture, and holder capture are admitted; only the child
return value is rejected:

  $ cat > thread_cross.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > const thread = @import("thread")
  > const process = @import("process")
  > pub struct Holder { pub f: fs.File }
  > fn work(f: fs.File): void { _ = f.close() }
  > fn make(): fs.File { unreachable }
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     const a = fs.open(bd, "/etc/hosts")?
  >     const h1 = thread.spawn(work, [a])
  >     _ = h1.join()
  >     const b = fs.open(bd, "/etc/hosts")?
  >     const h2 = thread.spawn(fn(): void { _ = b.close() })
  >     _ = h2.join()
  >     const c = fs.open(bd, "/etc/hosts")?
  >     thread.scope {
  >         const h3 = thread.spawn(fn(): void { _ = c.close() })
  >         _ = h3.join()
  >     }
  >     const h4 = thread.spawn(make)
  >     _ = h4.join()
  >     var args_storage: [0]str
  >     const child = process.spawn(bd, "/bin/true", args_storage[0..0])?
  >     const h5 = thread.spawn(fn(): void { _ = process.wait(bd, child) })
  >     _ = h5.join()
  >     const d = fs.open(bd, "/etc/hosts")?
  >     const holder = Holder { f: d }
  >     const h6 = thread.spawn(fn(): void { _ = holder.f.close() })
  >     _ = h6.join()
  >     return
  > }
  > EOF
  $ ../../src/main.exe check thread_cross.va 2>&1 | grep -ac 'error\[E0518\]'
  1
  $ ../../src/main.exe check thread_cross.va 2>&1 | grep -am 1 -o 'a parent that detaches instead of joining would strand the'
  a parent that detaches instead of joining would strand the

A spawn argument inside unsafe is admitted the same way, because
the cleanup obligation does not depend on synchronization:

  $ cat > thread_unsafe.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > const thread = @import("thread")
  > fn work(f: fs.File): void { _ = f.close() }
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     const a = fs.open(bd, "/etc/hosts")?
  >     const h = unsafe { thread.spawn(work, [a]) }
  >     _ = h.join()
  >     return
  > }
  > EOF
  $ ../../src/main.exe check thread_unsafe.va 2>&1 | grep -ac 'error\[E0518\]'
  0
  [1]

Retained optional and error-union bindings, a retained parameter,
and an aggregate wrapping the handle in an optional:

  $ cat > retained.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > pub struct Holder { pub f: ?fs.File }
  > const File = fs.File
  > const FsError = fs.FsError
  > const BackdropError = backdrop.BackdropError
  > fn take(r: fs.File | fs.FsError): void {
  >     switch r {
  >         case File => |f| { _ = f.close() }
  >         case FsError => |e| { _ = e }
  >     }
  > }
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     const retained = fs.open(bd, "/etc/hosts")
  >     switch retained {
  >         case File => |f| { _ = f.close() }
  >         case FsError => |e| { _ = e }
  >         case BackdropError => |e| { _ = e }
  >     }
  >     const f = fs.open(bd, "/etc/hosts")?
  >     var maybe: ?fs.File = f
  >     if (maybe) |x| { _ = x.close() }
  >     const g = fs.open(bd, "/etc/hosts")?
  >     const holder = Holder { f: g }
  >     if (holder.f) |x| { _ = x.close() }
  >     return
  > }
  > EOF
  $ ../../src/main.exe check retained.va 2>&1 | grep -ac 'error\[E0518\]'
  4
  $ ../../src/main.exe check retained.va 2>&1 | grep -am 1 -o 'extracting a fallible result immediately with `?` or `switch`'
  extracting a fallible result immediately with `?` or `switch`

Heap slice and pointer storage, and the allocation that creates
the storage, including a store inside unsafe:

  $ cat > heap_store.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > const mem = @import("mem")
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     var storage: [4096]u8
  >     var fixed = mem.heap.fixed(storage[0..4096])
  >     defer unsafe { fixed.deinit() }
  >     var alloc = fixed.allocator()
  >     var xs = mem.alloc_slice(fs.File, alloc, 1)?
  >     const f = fs.open(bd, "/etc/hosts")?
  >     xs[0] = f
  >     return
  > }
  > EOF
  $ ../../src/main.exe check heap_store.va 2>&1 | grep -ac 'error\[E0518\]'
  1
  $ cat > ptr_store.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > const mem = @import("mem")
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     var storage: [4096]u8
  >     var fixed = mem.heap.fixed(storage[0..4096])
  >     defer unsafe { fixed.deinit() }
  >     var alloc = fixed.allocator()
  >     const slot = mem.create(fs.File, alloc)?
  >     const f = fs.open(bd, "/etc/hosts")?
  >     unsafe { *slot = f }
  >     return
  > }
  > EOF
  $ ../../src/main.exe check ptr_store.va 2>&1 | grep -ac 'error\[E0518\]'
  1

Positive controls compile and run: immediate ? extraction, switch
extraction, a helper returning the fallible result, by-value
transfer, a struct field finished through the struct, and a child
handed back through a payload and finished by the caller. Plain
spawn and a channel of cancel sources stay legal:

  $ cat > positive.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > const thread = @import("thread")
  > const sync = @import("sync")
  > const process = @import("process")
  > const fmt = @import("fmt")
  > const File = fs.File
  > const FsError = fs.FsError
  > const BackdropError = backdrop.BackdropError
  > pub struct Holder { pub f: fs.File }
  > fn open_it(bd: backdrop.Backdrop): fs.File | fs.FsError | backdrop.BackdropError {
  >     return fs.open(bd, "/etc/hosts")
  > }
  > fn finish(f: fs.File): void { _ = f.close() }
  > fn work(): i32 { return 7 }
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
  > pub fn chan_ok(c: sync.Channel(backdrop.CancelSource)): void { _ = c }
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     const a = open_it(bd)?
  >     finish(a)
  >     switch fs.open(bd, "/etc/hosts") {
  >         case File => |f| { _ = f.close() }
  >         case FsError => |e| { _ = e }
  >         case BackdropError => |e| { _ = e }
  >     }
  >     const holder = Holder { f: fs.open(bd, "/etc/hosts")? }
  >     _ = holder.f.close()
  >     var args_storage: [0]str
  >     const child = process.spawn(bd, "/bin/true", args_storage[0..0])?
  >     const outcome = process.wait(bd, child)?
  >     switch outcome {
  >         case process.WaitOutcome.Exited => |code| { fmt.println("child {}", [code])? }
  >         case process.WaitOutcome.Cancelled => |returned| { reap(returned)? }
  >         case process.WaitOutcome.DeadlineExceeded => |returned| { reap(returned)? }
  >     }
  >     const h = thread.spawn(work)
  >     const joined = h.join()?
  >     fmt.println("spawn {}", [joined])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run positive.va; echo exit=$?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> positive.va:52:5
     |
  52 |     return
     |     ^^^^^^
  child 0
  spawn 7
  exit=0

The explanation names the fix without internal identifiers:

  $ ../../src/main.exe explain E0518
  E0518
  E0518: This handle cannot be stored or moved there yet, because the obligation to finish it exactly once could be lost: it could be forgotten, left queued or unclosed when an operation fails, or copied out and finished twice. Keep it in its own named binding, extract it immediately with `?` or `switch`, and finish it explicitly. A file, stream, or child may be passed or captured into `thread.spawn`, where generated cleanup finishes it if starting the child fails; it cannot be returned from a child, queued in a channel, shared across parallel workers, or kept under a slice or pointer.
