Cancellation: backdrop-first io, canonical IoError |
BackdropError, Linux ppoll wake on cancel/deadline without touching
inherited descriptor flags, partial progress, regular-file chunk
limitation, cancellable sleep and process wait, and fmt.println
staying uncancellable. OwnedBackdrop clones close in any order
with only the final close cancelling. Non-Linux targets are
check-only here.

  $ cat > stdin_deadline.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > const backdrop = @import("backdrop")
  > fn main(): void | error {
  >     const bd = backdrop.root().with_timeout(100000000)
  >     var stdin = io.stdin()
  >     var buf: [4]u8
  >     const r = stdin.read_exact(bd, buf[0..4])
  >     if @is_error(r) {
  >         fmt.println("deadline {} cancel {}", [r == backdrop.BackdropError.DeadlineExceeded, r == backdrop.BackdropError.Canceled])?
  >     } else {
  >         fmt.println("read ok")?
  >     }
  >     return
  > }
  > EOF
  $ cat > stdin_cancel.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > const backdrop = @import("backdrop")
  > const heap = @import("heap")
  > const thread = @import("thread")
  > const time = @import("time")
  > fn main(): void | error {
  >     var storage: [512]u8
  >     var fixed = heap.fixed(storage[0..512])
  >     defer unsafe { fixed.deinit() }
  >     const pair = backdrop.with_cancel(fixed.allocator())?
  >     const owned = pair.0
  >     const bd = owned.backdrop()
  >     const src = pair.1
  >     defer src.close()
  >     defer owned.close()
  >     thread.scope {
  >         const h = thread.spawn(fn(): bool {
  >             var stdin = io.stdin()
  >             var buf: [4]u8
  >             const r = stdin.read_exact(bd, buf[0..4])
  >             if @is_error(r) { return r == backdrop.BackdropError.Canceled }
  >             return false
  >         })
  >         _ = thread.sleep(backdrop.root(), time.Duration.from_millis(100))
  >         src.cancel()
  >         const joined = h.join()
  >         if @is_error(joined) {
  >             fmt.println("join panicked")?
  >         } else {
  >             fmt.println("cancelled {}", [joined])?
  >         }
  >     }
  >     return
  > }
  > EOF
  $ cat > stdin_partial.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > const backdrop = @import("backdrop")
  > fn main(): void | error {
  >     var stdin = io.stdin()
  >     var buf: [8]u8
  >     const n = stdin.read(backdrop.root(), buf[0..8])
  >     if @is_error(n) {
  >         fmt.println("first error")?
  >         return
  >     }
  >     const bd = backdrop.root().with_timeout(100000000)
  >     const r = stdin.read_exact(bd, buf[0..8])
  >     if @is_error(r) {
  >         fmt.println("partial {} then deadline {}", [n, r == backdrop.BackdropError.DeadlineExceeded])?
  >     } else {
  >         fmt.println("partial {} then ok", [n])?
  >     }
  >     return
  > }
  > EOF
  $ cat > stdout_block.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > const backdrop = @import("backdrop")
  > fn main(): void | error {
  >     var data: [65536]u8
  >     var i: usize = 0
  >     while i < 65536 {
  >         data[i] = 120
  >         i = i + 1
  >     }
  >     var stdout = io.stdout()
  >     const bd = backdrop.root().with_timeout(200000000)
  >     var total: usize = 0
  >     var deadline = false
  >     while total < 1048576 {
  >         const r = stdout.write(bd, data[0..65536])
  >         if @is_error(r) {
  >             deadline = r == backdrop.BackdropError.DeadlineExceeded
  >             break
  >         }
  >         total = total + r
  >     }
  >     fmt.eprintln("deadline {} partial {}", [deadline, total > 0 && total < 1048576])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe build stdin_deadline.va -o stdin_deadline && ../../src/main.exe build stdin_cancel.va -o stdin_cancel && ../../src/main.exe build stdin_partial.va -o stdin_partial && ../../src/main.exe build stdout_block.va -o stdout_block && echo built
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> stdin_deadline.va:14:5
     |
  14 |     return
     |     ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> stdin_cancel.va:34:5
     |
  34 |     return
     |     ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> stdin_partial.va:19:5
     |
  19 |     return
     |     ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> stdout_block.va:24:5
     |
  24 |     return
     |     ^^^^^^
  built
  $ cat > harness.py <<'PYEOF'
  > import subprocess, os, fcntl, time
  > def run_held_open(argv, feed=b""):
  >     r, w = os.pipe()
  >     if feed:
  >         os.write(w, feed)
  >     before = fcntl.fcntl(r, fcntl.F_GETFL)
  >     p = subprocess.Popen(argv, stdin=r, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
  >     out, err = p.communicate(timeout=10)
  >     after = fcntl.fcntl(r, fcntl.F_GETFL)
  >     os.close(r); os.close(w)
  >     print(out.decode().strip(), "flags-unchanged", before == after, "nonblock", bool(after & os.O_NONBLOCK))
  > run_held_open(["./stdin_deadline"])
  > run_held_open(["./stdin_cancel"])
  > run_held_open(["./stdin_partial"], feed=b"ab")
  > # Blocked stdout write: parent does not drain until the child exits.
  > r, w = os.pipe()
  > before = fcntl.fcntl(w, fcntl.F_GETFL)
  > p = subprocess.Popen(["./stdout_block"], stdin=subprocess.DEVNULL, stdout=w, stderr=subprocess.PIPE)
  > _, err = p.communicate(timeout=10)
  > after = fcntl.fcntl(w, fcntl.F_GETFL)
  > os.close(w)
  > drained = 0
  > while True:
  >     chunk = os.read(r, 65536)
  >     if not chunk:
  >         break
  >     drained += len(chunk)
  > os.close(r)
  > print(err.decode().strip(), "drained-partial", 0 < drained < 1048576, "flags-unchanged", before == after)
  > PYEOF
  $ python3 harness.py
  deadline true cancel false flags-unchanged True nonblock False
  cancelled true flags-unchanged True nonblock False
  partial 2 then deadline true flags-unchanged True nonblock False
  deadline true partial true drained-partial True flags-unchanged True

Sleep and process wait wake on deadline/cancel; cancelling wait
never kills the child, which stays waitable. Cancel wins a tie
with an already-expired deadline.

  $ cat > sleep_wait.va <<'EOF'
  > const fmt = @import("fmt")
  > const backdrop = @import("backdrop")
  > const heap = @import("heap")
  > const thread = @import("thread")
  > const time = @import("time")
  > const process = @import("process")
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
  >     const bd = backdrop.root().with_timeout(50000000)
  >     const slept = thread.sleep(bd, time.Duration.from_seconds(5))
  >     if @is_error(slept) {
  >         fmt.println("sleep deadline {}", [slept == backdrop.BackdropError.DeadlineExceeded])?
  >     }
  >     var storage: [512]u8
  >     var fixed = heap.fixed(storage[0..512])
  >     defer unsafe { fixed.deinit() }
  >     const pair = backdrop.with_cancel(fixed.allocator())?
  >     const owned = pair.0
  >     const child_bd = owned.backdrop().with_timeout(0)
  >     const src = pair.1
  >     src.cancel()
  >     const checked = child_bd.check()
  >     src.close()
  >     owned.close()
  >     if @is_error(checked) {
  >         fmt.println("cancel wins {}", [checked == backdrop.BackdropError.Canceled])?
  >     }
  >     var no_args_storage: [1]str = ["5"]
  >     const child = process.spawn(backdrop.root(), "/bin/sleep", no_args_storage[0..1])?
  >     const wait_bd = backdrop.root().with_timeout(100000000)
  >     const waited = process.wait(wait_bd, child)?
  >     switch waited {
  >         case process.WaitOutcome.Exited => |code| {
  >             fmt.println("wait exited {}", [code])?
  >         }
  >         case process.WaitOutcome.Cancelled => |returned| {
  >             _ = returned.kill(9)
  >             const reaped = process.wait(backdrop.root(), returned)?
  >             switch reaped {
  >                 case process.WaitOutcome.Exited => |code| {
  >                     fmt.println("wait cancelled")?
  >                     fmt.println("reaped signal {}", [code])?
  >                 }
  >                 case process.WaitOutcome.Cancelled => |again| { reap(again)? }
  >                 case process.WaitOutcome.DeadlineExceeded => |again| { reap(again)? }
  >             }
  >         }
  >         case process.WaitOutcome.DeadlineExceeded => |returned| {
  >             _ = returned.kill(9)
  >             const reaped = process.wait(backdrop.root(), returned)?
  >             switch reaped {
  >                 case process.WaitOutcome.Exited => |code| {
  >                     fmt.println("wait deadline true")?
  >                     fmt.println("reaped signal {}", [code])?
  >                 }
  >                 case process.WaitOutcome.Cancelled => |again| { reap(again)? }
  >                 case process.WaitOutcome.DeadlineExceeded => |again| { reap(again)? }
  >             }
  >         }
  >     }
  >     return
  > }
  > EOF
  $ ../../src/main.exe run sleep_wait.va; echo exit=$?
  warning[W0022]: `no_args_storage` is declared with `var` but never changed; use `const` so readers know it stays put
     --> sleep_wait.va:27:9
     |
  27 |     var no_args_storage: [1]str = ["5"]
     |         ^^^^^^^^^^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> sleep_wait.va:73:5
     |
  73 |     return
     |     ^^^^^^
  sleep deadline true
  cancel wins true
  wait deadline true
  reaped signal -9
  exit=0

Regular files: a fired backdrop fails before the chunk; one
in-flight chunk cannot be cancelled. fmt.println uses the root
backdrop internally and is not cancellable; fmt.write with a fired
backdrop writes nothing.

  $ cat > regular_fmt.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > const heap = @import("heap")
  > const mem = @import("mem")
  > fn main(): void | error {
  >     var storage: [1024]u8
  >     var fixed = heap.fixed(storage[0..1024])
  >     defer unsafe { fixed.deinit() }
  >     var alloc = fixed.allocator()
  >     const bd = backdrop.root()
  >     const path = "va-cancel-regular.txt"
  >     fs.write_file(bd, path, mem.bytes_from_str("hello regular"))?
  >     const pair = backdrop.with_cancel(alloc)?
  >     const owned = pair.0
  >     const fired = owned.backdrop()
  >     const src = pair.1
  >     defer src.close()
  >     defer owned.close()
  >     src.cancel()
  >     const file = fs.open(bd, path)?
  >     defer { _ = file.close() }
  >     var buf: [16]u8
  >     const blocked = fs.read(fired, file, buf[0..16])
  >     if @is_error(blocked) {
  >         fmt.println("regular precheck {}", [blocked == backdrop.BackdropError.Canceled])?
  >     }
  >     var out_buf: [32]u8
  >     var fw = io.fixed_writer(out_buf[0..32])
  >     var w = fw.writer()
  >     const wrote = fmt.write(fired, &w, "nope", [])
  >     if @is_error(wrote) {
  >         fmt.println("fmt.write cancelled {} wrote {}", [wrote == backdrop.BackdropError.Canceled, fw.written().len])?
  >     }
  >     fmt.println("println still prints")?
  >     var reader = file.reader()?
  >     defer { _ = reader.close() }
  >     const pair2 = backdrop.with_cancel(alloc)?
  >     const owned2 = pair2.0
  >     const fired2 = owned2.backdrop()
  >     const src2 = pair2.1
  >     defer src2.close()
  >     defer owned2.close()
  >     src2.cancel()
  >     const per_call = reader.read(fired2, buf[0..16])
  >     if @is_error(per_call) {
  >         fmt.println("reader per-call {}", [per_call == backdrop.BackdropError.Canceled])?
  >     }
  >     const n = reader.read(bd, buf[0..16])?
  >     fmt.println("regular read {}", [n])?
  >     fs.remove(bd, path)?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run regular_fmt.va; echo exit=$?
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
     --> regular_fmt.va:11:9
     |
  11 |     var alloc = fixed.allocator()
     |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> regular_fmt.va:53:5
     |
  53 |     return
     |     ^^^^^^
  regular precheck true
  fmt.write cancelled true wrote 0
  println still prints
  reader per-call true
  regular read 13
  exit=0

Non-Linux targets check only in this slice: the program typechecks
for macOS, Windows, and WASI, but cancellation wake behaviour there
is unverified. Freestanding backdrop and in-memory adapters check
and precheck without a hosted layer.

  $ ../../src/main.exe check -t x86_64-macos-none stdin_deadline.va; echo macos=$?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> stdin_deadline.va:14:5
     |
  14 |     return
     |     ^^^^^^
  macos=0
  $ ../../src/main.exe check -t x86_64-windows-none stdin_deadline.va; echo windows=$?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> stdin_deadline.va:14:5
     |
  14 |     return
     |     ^^^^^^
  windows=0
  $ ../../src/main.exe check -t wasm32-wasi-none stdin_deadline.va; echo wasi=$?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> stdin_deadline.va:14:5
     |
  14 |     return
     |     ^^^^^^
  wasi=0
  $ cat > freestanding_bd.va <<'EOF'
  > const io = @import("io")
  > const backdrop = @import("backdrop")
  > const heap = @import("heap")
  > fn main(): i32 {
  >     var in_buf: [4]u8 = [104, 105, 33, 33]
  >     var sr = io.slice_reader(in_buf[0..4])
  >     var r = sr.reader()
  >     var got: [4]u8
  >     var storage: [512]u8
  >     var fixed = heap.fixed(storage[0..512])
  >     defer unsafe { fixed.deinit() }
  >     const pair = backdrop.with_cancel(fixed.allocator())
  >     if @is_error(pair) { return 3 }
  >     const owned = pair.0
  >     const fired = owned.backdrop()
  >     const src = pair.1
  >     src.cancel()
  >     const blocked = r.read_exact(fired, got[0..4])
  >     src.close()
  >     owned.close()
  >     if !@is_error(blocked) { return 1 }
  >     const ok = r.read_exact(backdrop.root(), got[0..4])
  >     if @is_error(ok) { return 2 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check --freestanding freestanding_bd.va; echo freestanding=$?
  warning[W0022]: `in_buf` is declared with `var` but never changed; use `const` so readers know it stays put
    --> freestanding_bd.va:5:9
    |
  5 |     var in_buf: [4]u8 = [104, 105, 33, 33]
    |         ^^^^^^
  freestanding=0

OwnedBackdrop: clones close in different orders and only the final
close cancels, a clone stays usable after the other handle closes,
CancelSource.close() cancels immediately despite live clones, and a
too-small allocator is AllocError rather than a panic.

  $ cat > owned_clone.va <<'EOF'
  > const fmt = @import("fmt")
  > const backdrop = @import("backdrop")
  > const heap = @import("heap")
  > const mem = @import("mem")
  > fn main(): void | error {
  >     var storage: [2048]u8
  >     var fixed = heap.fixed(storage[0..2048])
  >     defer unsafe { fixed.deinit() }
  >     var alloc = fixed.allocator()
  >     const pair = backdrop.with_cancel(alloc)?
  >     const owned = pair.0
  >     const src = pair.1
  >     const clone = owned.clone()
  >     const bd = clone.backdrop()
  >     owned.close()
  >     const clone_live = !bd.is_done() && !clone.backdrop().is_done()
  >     clone.close()
  >     const final_cancels = bd.is_done()
  >     src.close()
  >     const pair2 = backdrop.with_cancel(alloc)?
  >     const owned2 = pair2.0
  >     const src2 = pair2.1
  >     const clone2 = owned2.clone()
  >     const bd2 = owned2.backdrop()
  >     clone2.close()
  >     const original_live = !bd2.is_done()
  >     owned2.close()
  >     const final_cancels2 = bd2.is_done()
  >     src2.close()
  >     const pair3 = backdrop.with_cancel(alloc)?
  >     const owned3 = pair3.0
  >     const src3 = pair3.1
  >     const clone3 = owned3.clone()
  >     const bd3 = clone3.backdrop()
  >     src3.close()
  >     const source_cancels = bd3.is_done()
  >     owned3.close()
  >     clone3.close()
  >     var tiny_storage: [16]u8
  >     var tiny = heap.fixed(tiny_storage[0..16])
  >     defer unsafe { tiny.deinit() }
  >     const failed = backdrop.with_cancel(tiny.allocator())
  >     var oom = false
  >     if @is_error(failed) {
  >         oom = failed == mem.AllocError.OutOfMemory
  >     } else {
  >         const fo = failed.0
  >         const fs = failed.1
  >         fo.close()
  >         fs.close()
  >     }
  >     fmt.println("clone live {} final {} original live {} final2 {} source {} oom {}", [clone_live, final_cancels, original_live, final_cancels2, source_cancels, oom])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run owned_clone.va; echo exit=$?
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
    --> owned_clone.va:9:9
    |
  9 |     var alloc = fixed.allocator()
    |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> owned_clone.va:53:5
     |
  53 |     return
     |     ^^^^^^
  clone live true final true original live true final2 true source true oom true
  exit=0

The final owned close wakes a blocked watcher; closing one clone
while another is live does not. The cancel source is still live
here: final owned closure cancels on its own.

  $ cat > owned_wake.va <<'EOF'
  > const fmt = @import("fmt")
  > const backdrop = @import("backdrop")
  > const heap = @import("heap")
  > const thread = @import("thread")
  > const time = @import("time")
  > fn main(): void | error {
  >     var storage: [512]u8
  >     var fixed = heap.fixed(storage[0..512])
  >     defer unsafe { fixed.deinit() }
  >     const pair = backdrop.with_cancel(fixed.allocator())?
  >     const owned = pair.0
  >     const src = pair.1
  >     defer src.close()
  >     const clone = owned.clone()
  >     const bd = clone.backdrop()
  >     thread.scope {
  >         const h = thread.spawn(fn(): bool {
  >             const slept = thread.sleep(bd, time.Duration.from_seconds(5))
  >             if @is_error(slept) { return slept == backdrop.BackdropError.Canceled }
  >             return false
  >         })
  >         _ = thread.sleep(backdrop.root(), time.Duration.from_millis(100))
  >         owned.close()
  >         const still_live = !bd.is_done()
  >         clone.close()
  >         const joined = h.join()
  >         if @is_error(joined) {
  >             fmt.println("join panicked")?
  >         } else {
  >             fmt.println("still live {} woke cancelled {}", [still_live, joined])?
  >         }
  >     }
  >     return
  > }
  > EOF
  $ ../../src/main.exe run owned_wake.va; echo exit=$?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> owned_wake.va:33:5
     |
  33 |     return
     |     ^^^^^^
  still live true woke cancelled true
  exit=0

Synchronized handles cross threads in safe code: #[synchronized]
OwnedBackdrop and CancelSource move by unscoped capture, spawn
argument, detached capture (the capture environment is copied, so
the parent frame may return), channel send, and scope capture of a
clone. Capture consumes the handle. The Backdrop view itself still
cannot cross unscoped or ride a channel, and a user type cannot
claim #[synchronized].

  $ cat > sync_spawn.va <<'EOF'
  > const fmt = @import("fmt")
  > const backdrop = @import("backdrop")
  > const heap = @import("heap")
  > const thread = @import("thread")
  > const time = @import("time")
  > const sync = @import("sync")
  > 
  > fn canceller(src: backdrop.CancelSource): void {
  >     _ = thread.sleep(backdrop.root(), time.Duration.from_millis(50))
  >     src.cancel()
  >     src.cancel()
  >     src.close()
  >     return
  > }
  > 
  > fn spawn_detached(src: backdrop.CancelSource): void {
  >     const delay: i64 = 80
  >     const h = thread.spawn(fn(): void {
  >         _ = thread.sleep(backdrop.root(), time.Duration.from_millis(delay))
  >         src.cancel()
  >         src.close()
  >         return
  >     })
  >     h.detach()
  >     return
  > }
  > 
  > fn main(): void | error {
  >     var alloc = heap.page()
  >     // Unscoped capture move: child cancels parent blocked sleep.
  >     const pair = backdrop.with_cancel(alloc)?
  >     const owned = pair.0
  >     const src = pair.1
  >     const bd = owned.backdrop()
  >     const h = thread.spawn(fn(): void {
  >         _ = thread.sleep(backdrop.root(), time.Duration.from_millis(50))
  >         src.cancel()
  >         src.cancel()
  >         src.close()
  >         return
  >     })
  >     const slept = thread.sleep(bd, time.Duration.from_seconds(5))
  >     const capture_canceled = @is_error(slept) && slept == backdrop.BackdropError.Canceled
  >     _ = h.join()
  >     owned.close()
  >     // Spawn argument move.
  >     const pair2 = backdrop.with_cancel(alloc)?
  >     const owned2 = pair2.0
  >     const src2 = pair2.1
  >     const bd2 = owned2.backdrop()
  >     const h2 = thread.spawn(canceller, [src2])
  >     const slept2 = thread.sleep(bd2, time.Duration.from_seconds(5))
  >     const arg_canceled = @is_error(slept2) && slept2 == backdrop.BackdropError.Canceled
  >     _ = h2.join()
  >     owned2.close()
  >     // Detached capture: parent helper frame returns before child runs.
  >     const pair3 = backdrop.with_cancel(alloc)?
  >     const owned3 = pair3.0
  >     const src3 = pair3.1
  >     const bd3 = owned3.backdrop()
  >     spawn_detached(src3)
  >     const slept3 = thread.sleep(bd3, time.Duration.from_seconds(5))
  >     const detached_canceled = @is_error(slept3) && slept3 == backdrop.BackdropError.Canceled
  >     owned3.close()
  >     // Channel move of CancelSource.
  >     const chan = sync.Channel(backdrop.CancelSource).init_page(1)?
  >     const tx = chan.0
  >     const rx = chan.1
  >     defer rx.deinit()
  >     defer tx.close()
  >     const pair4 = backdrop.with_cancel(alloc)?
  >     const owned4 = pair4.0
  >     const src4 = pair4.1
  >     const bd4 = owned4.backdrop()
  >     const sent = tx.send(backdrop.root(), src4)
  >     var channel_sent = false
  >     if sent == null {
  >         channel_sent = true
  >     } else {
  >         const returned = sent.?.value
  >         returned.close()
  >     }
  >     const got = rx.recv(backdrop.root())
  >     if @is_error(got) {
  >         owned4.close()
  >         return
  >     }
  >     const received = got
  >     received.cancel()
  >     received.close()
  >     const channel_canceled = channel_sent && bd4.is_done()
  >     owned4.close()
  >     // Scope capture of a clone; parent keeps the original.
  >     const pair5 = backdrop.with_cancel(alloc)?
  >     const owned5 = pair5.0
  >     const src5 = pair5.1
  >     defer src5.close()
  >     const clone5 = owned5.clone()
  >     const bd5 = owned5.backdrop()
  >     var scope_live = false
  >     thread.scope {
  >         const h5 = thread.spawn(fn(): void {
  >             _ = thread.sleep(backdrop.root(), time.Duration.from_millis(30))
  >             clone5.close()
  >             return
  >         })
  >         owned5.close()
  >         scope_live = !bd5.is_done()
  >         _ = h5.join()
  >     }
  >     const scope_final = bd5.is_done()
  >     fmt.println("capture {} arg {} detached {} channel {} scope live {} scope final {}", [capture_canceled, arg_canceled, detached_canceled, channel_canceled, scope_live, scope_final])?
  >     return
  > }
  > EOF
  $ timeout 20 ../../src/main.exe run sync_spawn.va; echo exit=$?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> sync_spawn.va:13:5
     |
  13 |     return
     |     ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> sync_spawn.va:22:9
     |
  22 |         return
     |         ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> sync_spawn.va:25:5
     |
  25 |     return
     |     ^^^^^^
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
     --> sync_spawn.va:29:9
     |
  29 |     var alloc = heap.page()
     |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> sync_spawn.va:40:9
     |
  40 |         return
     |         ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
      --> sync_spawn.va:105:13
      |
  105 |             return
      |             ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
      --> sync_spawn.va:113:5
      |
  113 |     return
      |     ^^^^^^
  capture true arg true detached true channel true scope live true scope final true
  exit=0

Concurrent closes in different orders, repeated cancel racing the
final close, a blocked watcher that must wake, and late
registration against the closed node failing Canceled at once,
stressed over many nodes.

  $ cat > sync_stress.va <<'EOF'
  > const fmt = @import("fmt")
  > const backdrop = @import("backdrop")
  > const heap = @import("heap")
  > const mem = @import("mem")
  > const thread = @import("thread")
  > const time = @import("time")
  > 
  > fn run_one(i: i64, alloc: mem.Allocator): bool | mem.AllocError {
  >     const pair = backdrop.with_cancel(alloc)?
  >     const owned = pair.0
  >     const src = pair.1
  >     const clone1 = owned.clone()
  >     const clone2 = owned.clone()
  >     const bd = owned.backdrop()
  >     const d1: i64 = i % 3
  >     const d2: i64 = (i + 1) % 3
  >     const watcher = thread.spawn(fn(): bool {
  >         const slept = thread.sleep(clone1.backdrop(), time.Duration.from_seconds(5))
  >         clone1.close()
  >         if @is_error(slept) { return slept == backdrop.BackdropError.Canceled }
  >         return false
  >     })
  >     const closer = thread.spawn(fn(): void {
  >         _ = thread.sleep(backdrop.root(), time.Duration.from_millis(d2))
  >         clone2.close()
  >         return
  >     })
  >     _ = thread.sleep(backdrop.root(), time.Duration.from_millis(d1))
  >     src.cancel()
  >     src.cancel()
  >     owned.close()
  >     src.close()
  >     const woke = watcher.join()
  >     _ = closer.join()
  >     var ok = true
  >     if @is_error(woke) { ok = false } else if !woke { ok = false }
  >     if !bd.is_done() { ok = false }
  >     const late = thread.sleep(bd, time.Duration.from_seconds(5))
  >     if !@is_error(late) || late != backdrop.BackdropError.Canceled { ok = false }
  >     return ok
  > }
  > 
  > fn main(): void | error {
  >     var alloc = heap.page()
  >     var i: i64 = 0
  >     var ok = true
  >     while i < 120 {
  >         if !run_one(i, alloc)? { ok = false }
  >         i = i + 1
  >     }
  >     fmt.println("stress {}", [ok])?
  >     return
  > }
  > EOF
  $ timeout 60 ../../src/main.exe run sync_stress.va; echo exit=$?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> sync_stress.va:26:9
     |
  26 |         return
     |         ^^^^^^
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
     --> sync_stress.va:44:9
     |
  44 |     var alloc = heap.page()
     |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> sync_stress.va:52:5
     |
  52 |     return
     |     ^^^^^^
  stress true
  exit=0

A moved CancelSource cancels blocked io from another thread.

  $ cat > sync_io.va <<'EOF'
  > const fmt = @import("fmt")
  > const backdrop = @import("backdrop")
  > const heap = @import("heap")
  > const io = @import("io")
  > const thread = @import("thread")
  > const time = @import("time")
  > fn main(): void | error {
  >     var alloc = heap.page()
  >     const pair = backdrop.with_cancel(alloc)?
  >     const owned = pair.0
  >     const src = pair.1
  >     const bd = owned.backdrop()
  >     const h = thread.spawn(fn(): void {
  >         _ = thread.sleep(backdrop.root(), time.Duration.from_millis(80))
  >         src.cancel()
  >         src.close()
  >         return
  >     })
  >     var stdin = io.stdin()
  >     var buf: [4]u8
  >     const got = stdin.read_exact(bd, buf[0..4])
  >     const canceled = @is_error(got) && got == backdrop.BackdropError.Canceled
  >     _ = h.join()
  >     owned.close()
  >     fmt.println("io canceled {}", [canceled])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe build sync_io.va -o sync_io && (sleep 2; printf x) | timeout 10 ./sync_io; echo exit=$?
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
    --> sync_io.va:8:9
    |
  8 |     var alloc = heap.page()
    |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> sync_io.va:17:9
     |
  17 |         return
     |         ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> sync_io.va:26:5
     |
  26 |     return
     |     ^^^^^^
  io canceled true
  exit=0

  $ cat > neg_capture.va <<'EOF'
  > const backdrop = @import("backdrop")
  > const heap = @import("heap")
  > const thread = @import("thread")
  > fn main(): void | error {
  >     var alloc = heap.page()
  >     const pair = backdrop.with_cancel(alloc)?
  >     const owned = pair.0
  >     const src = pair.1
  >     const h = thread.spawn(fn(): void {
  >         src.close()
  >         return
  >     })
  >     src.close()
  >     _ = h.join()
  >     owned.close()
  >     return
  > }
  > EOF
  $ cat > neg_chan_view.va <<'EOF'
  > const backdrop = @import("backdrop")
  > const sync = @import("sync")
  > fn main(): void | error {
  >     const chan = sync.Channel(backdrop.Backdrop).init_page(1)?
  >     const tx = chan.0
  >     const rx = chan.1
  >     defer rx.deinit()
  >     defer tx.close()
  >     _ = tx.send(backdrop.root(), backdrop.root())
  >     return
  > }
  > EOF
  $ cat > neg_view_spawn.va <<'EOF'
  > const backdrop = @import("backdrop")
  > const heap = @import("heap")
  > const thread = @import("thread")
  > const time = @import("time")
  > fn main(): i32 {
  >     var storage: [512]u8
  >     var fixed = heap.fixed(storage[0..512])
  >     defer unsafe { fixed.deinit() }
  >     const pair = backdrop.with_cancel(fixed.allocator())
  >     if @is_error(pair) { return 3 }
  >     const owned = pair.0
  >     const src = pair.1
  >     const bd = owned.backdrop()
  >     const h = thread.spawn(fn(): bool {
  >         const slept = thread.sleep(bd, time.Duration.from_seconds(5))
  >         if @is_error(slept) { return slept == backdrop.BackdropError.Canceled }
  >         return false
  >     })
  >     _ = thread.sleep(backdrop.root(), time.Duration.from_millis(100))
  >     src.cancel()
  >     src.close()
  >     const joined = h.join()
  >     owned.close()
  >     if @is_error(joined) { return 1 }
  >     if joined { return 42 }
  >     return 2
  > }
  > EOF
  $ cat > neg_user_sync.va <<'EOF'
  > #[synchronized]
  > pub struct Handle {
  >     node: *u8
  > }
  > fn main(): i32 { return 42 }
  > EOF
  $ ../../src/main.exe check neg_capture.va 2>&1 | head -n 1
  error[E0502]: `src` was already finished with, so this backdrop.CancelSource cannot be used again
  $ ../../src/main.exe check neg_chan_view.va 2>&1 | head -n 1
  error[E0511]: a `backdrop.Backdrop` view is frame-bound and cannot be stored in a channel or synchronization payload. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
  $ ../../src/main.exe check neg_view_spawn.va 2>&1 | head -n 1
  error[E0511]: a `backdrop.Backdrop` view is frame-bound and cannot be captured by a closure handed to an unscoped `thread.spawn`. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
  $ ../../src/main.exe check neg_user_sync.va 2>&1 | head -n 1
  error[E0300]: #[synchronized] is only allowed on standard library types in this version: a user type cannot claim internally synchronized thread transfer yet. Share through a standard library synchronized type, or keep the value in one thread

Backdrop sink rules are type-based and recursive: a value whose type
contains a view at any depth, through an imported alias, a nested
imported struct, or a generic container, is frame-bound. Container
push and put, and synchronization payloads, reject the view and name
the OwnedBackdrop fix. Local use, downward arguments, scope child
capture and arguments, joined parallel workers, the initial
destructure of the with_cancel pair, and storing an OwnedBackdrop
stay legal.

  $ cat > bdlib.va <<'EOF'
  > const backdrop = @import("backdrop")
  > pub type View = backdrop.Backdrop
  > pub struct Holder { pub bd: backdrop.Backdrop }
  > pub struct Outer { pub inner: Holder }
  > pub fn Wrap(T: type): type { return struct { pub v: T } }
  > EOF
  $ cat > neg_imported_sink.va <<'EOF'
  > const lib = @import("./bdlib")
  > pub fn bad_alias(bd: lib.View): lib.View { return bd }
  > pub fn bad_outer(o: lib.Outer): lib.Outer { return o }
  > fn main(): void { return }
  > EOF
  $ ../../src/main.exe check neg_imported_sink.va 2>&1 | grep -c 'cannot be returned from a function'
  2
  $ cat > neg_generic_return.va <<'EOF'
  > const backdrop = @import("backdrop")
  > const collections = @import("collections")
  > pub fn bad_list(xs: collections.List(backdrop.Backdrop)): collections.List(backdrop.Backdrop) { return xs }
  > pub fn bad_map(m: collections.Map(i64, backdrop.Backdrop)): collections.Map(i64, backdrop.Backdrop) { return m }
  > fn main(): void { return }
  > EOF
  $ ../../src/main.exe check neg_generic_return.va 2>&1 | grep -c 'cannot be returned from a function'
  2
  $ cat > neg_container_sink.va <<'EOF'
  > const backdrop = @import("backdrop")
  > const collections = @import("collections")
  > pub fn bad_push(xs: collections.List(backdrop.Backdrop), bd: backdrop.Backdrop): void | error {
  >     xs.push(bd)?
  >     return
  > }
  > pub fn bad_put(m: collections.Map(i64, backdrop.Backdrop), bd: backdrop.Backdrop): void | error {
  >     m.put(1, bd)?
  >     return
  > }
  > fn main(): void { return }
  > EOF
  $ ../../src/main.exe check neg_container_sink.va 2>&1 | grep -c 'cannot be stored in a container or heap allocation'
  2
  $ cat > neg_mutex_view.va <<'EOF'
  > const backdrop = @import("backdrop")
  > const sync = @import("sync")
  > pub fn bad(bd: backdrop.Backdrop): void | error {
  >     var m = sync.Mutex(backdrop.Backdrop).init_page(bd)?
  >     _ = m
  >     return
  > }
  > fn main(): void { return }
  > EOF
  $ ../../src/main.exe check neg_mutex_view.va 2>&1 | grep -m 1 -o 'cannot be stored in a channel or synchronization payload'
  cannot be stored in a channel or synchronization payload
  $ cat > sink_allowed.va <<'EOF'
  > const fmt = @import("fmt")
  > const backdrop = @import("backdrop")
  > const heap = @import("heap")
  > const thread = @import("thread")
  > struct OwnedHolder { owned: backdrop.OwnedBackdrop }
  > fn read(bd: backdrop.Backdrop): bool { return bd.is_done() }
  > fn main(): void | error {
  >     var alloc = heap.page()
  >     const pair = backdrop.with_cancel(alloc)?
  >     const owned = pair.0
  >     const src = pair.1
  >     const bd = owned.backdrop()
  >     defer src.close()
  >     defer owned.close()
  >     var scoped = false
  >     thread.scope {
  >         const a = thread.spawn(fn(): bool { return bd.is_done() })
  >         const b = thread.spawn(fn(x: backdrop.Backdrop): bool { return x.is_done() }, [bd])
  >         const ja = a.join()
  >         const jb = b.join()
  >         scoped = !@is_error(ja) && !@is_error(jb)
  >     }
  >     var input: [2]i64 = [40, 2]
  >     var output: [2]i64
  >     thread.parallel_chunks(i64, i64, input[0..2], output[0..2], 2, fn(xs: []const i64, ys: []i64): void {
  >         _ = bd.is_done()
  >         ys[0] = xs[0]
  >         return
  >     })?
  >     const holder = OwnedHolder { owned: owned.clone() }
  >     holder.owned.close()
  >     const done = read(bd)
  >     src.cancel()
  >     fmt.println("sink allowed {} {} {} {}", [scoped, output[0], done, bd.is_done()])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run sink_allowed.va
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
    --> sink_allowed.va:8:9
    |
  8 |     var alloc = heap.page()
    |         ^^^^^
  warning[W0022]: `input` is declared with `var` but never changed; use `const` so readers know it stays put
     --> sink_allowed.va:23:9
     |
  23 |     var input: [2]i64 = [40, 2]
     |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> sink_allowed.va:28:9
     |
  28 |         return
     |         ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> sink_allowed.va:35:5
     |
  35 |     return
     |     ^^^^^^
  sink allowed true 40 false true
