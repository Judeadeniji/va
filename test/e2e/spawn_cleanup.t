Spawn failure cleanup: when starting a child fails, generated
cleanup finishes every must-consume argument and capture exactly
once in the parent, and join reports the failure as a panic-tagged
result. Files and streams are closed (the descriptor number is
reused by the next open), a child process is killed and reaped
(the pid is gone, not a zombie), a sender is closed (the receiver
observes a closed channel instead of blocking), a receiver is
deinited (a later send fails), and a cancel source is closed (the
backdrop is done). The debug-only VA_SPAWN_FAIL_AFTER hook forces
clone failure: the first n spawns proceed and every later spawn
fails. Release builds do not read the variable.

  $ cat > cleanup.va <<'EOF'
  > const thread = @import("thread")
  > const fs = @import("fs")
  > const process = @import("process")
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > const mem = @import("mem")
  > const fmt = @import("fmt")
  > const io = @import("io")
  > const CancelSource = backdrop.CancelSource
  > extern "c" fn __va_host_kill(pid: i64, signal: i64): i64
  > pub struct Holder { pub f: fs.File }
  > fn close_file(f: fs.File): void {
  >     _ = f.close()
  >     return
  > }
  > fn close_holder(holder: Holder): void {
  >     _ = holder.f.close()
  >     return
  > }
  > fn close_reader(r: fs.FileReader): void {
  >     _ = r.close()
  >     return
  > }
  > fn reap(child: process.Child): void | process.ProcessError {
  >     const outcome = process.wait(backdrop.root(), child)?
  >     switch outcome {
  >         case process.WaitOutcome.Exited => |code| { _ = code
  >             return }
  >         case process.WaitOutcome.Cancelled => |returned| { return reap(returned) }
  >         case process.WaitOutcome.DeadlineExceeded => |returned| { return reap(returned) }
  >     }
  > }
  > fn kill_child(child: process.Child): void | process.ProcessError {
  >     _ = child.kill(9)
  >     return reap(child)
  > }
  > fn consume_rx(rx: sync.Receiver(i32)): void {
  >     rx.deinit()
  >     return
  > }
  > fn consume_tx(tx: sync.Sender(i32)): void {
  >     const sent = tx.send(backdrop.root(), 42)
  >     _ = sent
  >     tx.close()
  >     return
  > }
  > fn main(): void | io.IoError | error {
  >     const bd = backdrop.root()
  >     const f = fs.open(bd, "/etc/hosts")?
  >     const fd = f.fd()
  >     _ = thread.spawn(close_file, [f]).join()
  >     const again = fs.open(bd, "/etc/hosts")?
  >     defer { _ = again.close() }
  >     if again.fd() == fd { fmt.println("file arg fd reused")? } else { fmt.println("file arg fd leaked")? }
  >     const g = fs.open(bd, "/etc/hosts")?
  >     const gfd = g.fd()
  >     _ = thread.spawn(fn(): void {
  >         _ = g.close()
  >         return
  >     }).join()
  >     const again2 = fs.open(bd, "/etc/hosts")?
  >     defer { _ = again2.close() }
  >     if again2.fd() == gfd { fmt.println("file capture fd reused")? } else { fmt.println("file capture fd leaked")? }
  >     const holder_file = fs.open(bd, "/etc/hosts")?
  >     const hfd = holder_file.fd()
  >     const holder = Holder { f: holder_file }
  >     _ = thread.spawn(close_holder, [holder]).join()
  >     const again3 = fs.open(bd, "/etc/hosts")?
  >     defer { _ = again3.close() }
  >     if again3.fd() == hfd { fmt.println("holder fd reused")? } else { fmt.println("holder fd leaked")? }
  >     const base = fs.open(bd, "/etc/hosts")?
  >     const reader = base.reader()?
  >     const rfd = reader.fd()
  >     _ = thread.spawn(close_reader, [reader]).join()
  >     _ = base.close()
  >     const again4 = fs.open(bd, "/etc/hosts")?
  >     defer { _ = again4.close() }
  >     const again5 = fs.open(bd, "/etc/hosts")?
  >     defer { _ = again5.close() }
  >     if again4.fd() == rfd || again5.fd() == rfd { fmt.println("reader fd reused")? } else { fmt.println("reader fd leaked")? }
  >     var args_storage: [1]str = ["30"]
  >     const child = process.spawn(bd, "/bin/sleep", args_storage[0..1])?
  >     const pid = child.pid()
  >     _ = thread.spawn(kill_child, [child]).join()
  >     if unsafe { __va_host_kill(pid, 0) } == 0 { fmt.println("child alive")? } else { fmt.println("child gone")? }
  >     const pair = sync.Channel(i32).init_page(2)?
  >     const tx = pair.0
  >     const rx = pair.1
  >     defer rx.deinit()
  >     _ = thread.spawn(consume_tx, [tx]).join()
  >     const got = rx.recv(bd)
  >     if @is_error(got) { fmt.println("channel closed")? } else { fmt.println("got {}", [got])? }
  >     var storage: [8192]u8
  >     var fixed = mem.heap.fixed(storage[0..8192])
  >     defer unsafe { fixed.deinit() }
  >     const alloc = fixed.allocator()
  >     const cancel_pair = backdrop.with_cancel(alloc)?
  >     const owned = cancel_pair.0
  >     const src = cancel_pair.1
  >     defer owned.close()
  >     const view = owned.backdrop()
  >     _ = thread.spawn(fn(): void {
  >         src.close()
  >         return
  >     }).join()
  >     if view.is_done() { fmt.println("backdrop done")? } else { fmt.println("backdrop live")? }
  >     const rx_pair = sync.Channel(i32).init_page(1)?
  >     const rx_tx = rx_pair.0
  >     const rx_rx = rx_pair.1
  >     defer rx_tx.close()
  >     _ = thread.spawn(consume_rx, [rx_rx]).join()
  >     const late = rx_tx.send(bd, 42)
  >     if late == null { fmt.println("receiver live")? } else { fmt.println("receiver gone")? }
  >     return
  > }
  > EOF
  $ ../../src/main.exe run cleanup.va 2>/dev/null; echo exit=$?
  file arg fd reused
  file capture fd reused
  holder fd reused
  reader fd reused
  child gone
  got 42
  backdrop done
  receiver gone
  exit=0
  $ VA_SPAWN_FAIL_AFTER=0 ../../src/main.exe run cleanup.va 2>/dev/null; echo exit=$?
  file arg fd reused
  file capture fd reused
  holder fd reused
  reader fd reused
  child gone
  channel closed
  backdrop done
  receiver gone
  exit=0

A join handle passed into a spawn whose start fails is detached
by cleanup. VA_SPAWN_FAIL_AFTER=1 lets the inner spawn proceed
and fails the outer spawn:

  $ cat > join_cleanup.va <<'EOF'
  > const thread = @import("thread")
  > const fmt = @import("fmt")
  > const io = @import("io")
  > fn inner(): i32 { return 5 }
  > fn work(h: thread.JoinHandle(i32)): i32 {
  >     const r = h.join()
  >     if @is_error(r) { return -1 }
  >     return r
  > }
  > fn main(): void | io.IoError {
  >     const inner_h = thread.spawn(inner)
  >     const outer = thread.spawn(work, [inner_h])
  >     const r = outer.join()
  >     if @is_error(r) { fmt.println("outer failed")? } else { fmt.println("outer {}", [r])? }
  >     return
  > }
  > EOF
  $ ../../src/main.exe run join_cleanup.va 2>/dev/null; echo exit=$?
  outer 5
  exit=0
  $ VA_SPAWN_FAIL_AFTER=1 ../../src/main.exe run join_cleanup.va 2>/dev/null; echo exit=$?
  outer failed
  exit=0

Routes with no safe generated finish stay rejected: a file
returned from a child, a must-consume handle under a slice, and a
file captured by parallel workers. A file queued in a channel is
admitted and closed when the last receiver is finished:

  $ cat > reject.va <<'EOF'
  > const thread = @import("thread")
  > const fs = @import("fs")
  > const sync = @import("sync")
  > const backdrop = @import("backdrop")
  > fn make(): fs.File { unreachable }
  > pub fn chan(c: sync.Channel(fs.File)): void { _ = c }
  > fn take(xs: []fs.File): void { _ = xs }
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     const h = thread.spawn(make)
  >     _ = h.join()
  >     var files: [1]fs.File = [fs.open(bd, "/etc/hosts")?]
  >     const h2 = unsafe { thread.spawn(take, [files[0..1]]) }
  >     _ = h2.join()
  >     var input: [2]i32 = [1, 2]
  >     var output: [2]i32 = [0, 0]
  >     const f = fs.open(bd, "/etc/hosts")?
  >     const r = thread.parallel_chunks(i32, i32, input[0..2], output[0..2], 2, fn(xs: []const i32, ys: []i32): void {
  >         _ = f.fd()
  >         ys[0] = xs[0]
  >         return
  >     })
  >     _ = r
  >     _ = f.close()
  >     return
  > }
  > EOF
  $ ../../src/main.exe check reject.va 2>&1 | grep -ac 'error\[E0517\]' || true
  0
  $ ../../src/main.exe check reject.va 2>&1 | grep -ac 'error\[E0518\]'
  3

A function value whose captures are not visible at the spawn site
is rejected even inside unsafe, because cleanup cannot finish
captures it cannot see:

  $ cat > unknown.va <<'EOF'
  > const thread = @import("thread")
  > fn run(f: fn(): i32): i32 {
  >     const h = unsafe { thread.spawn(f) }
  >     const r = h.join()
  >     return if @is_error(r) { 1 } else { r }
  > }
  > fn main(): i32 { return run(fn(): i32 { return 42 }) }
  > EOF
  $ ../../src/main.exe check unknown.va 2>&1 | grep -ac 'error\[E0518\]'
  1
  $ ../../src/main.exe check unknown.va 2>&1 | grep -am 1 -o 'its captures are not visible here'
  its captures are not visible here
