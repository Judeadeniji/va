Cancellation A: backdrop-first io, canonical IoError |
BackdropError, Linux ppoll wake on cancel/deadline without touching
inherited descriptor flags, partial progress, regular-file chunk
limitation, cancellable sleep and process wait, and fmt.println
staying uncancellable. Non-Linux targets are check-only here.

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
  > const thread = @import("thread")
  > const time = @import("time")
  > fn main(): void | error {
  >     const pair = backdrop.with_cancel()
  >     const bd = pair.0
  >     const src = pair.1
  >     defer src.close()
  >     thread.scope {
  >         const h = unsafe { thread.spawn(fn(): bool {
  >             var stdin = io.stdin()
  >             var buf: [4]u8
  >             const r = stdin.read_exact(bd, buf[0..4])
  >             if @is_error(r) { return r == backdrop.BackdropError.Canceled }
  >             return false
  >         }) }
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
  > const thread = @import("thread")
  > const time = @import("time")
  > const process = @import("process")
  > fn main(): void | error {
  >     const bd = backdrop.root().with_timeout(50000000)
  >     const slept = thread.sleep(bd, time.Duration.from_seconds(5))
  >     if @is_error(slept) {
  >         fmt.println("sleep deadline {}", [slept == backdrop.BackdropError.DeadlineExceeded])?
  >     }
  >     const pair = backdrop.with_cancel()
  >     const child_bd = pair.0.with_timeout(0)
  >     const src = pair.1
  >     src.cancel()
  >     const checked = child_bd.check()
  >     src.close()
  >     if @is_error(checked) {
  >         fmt.println("cancel wins {}", [checked == backdrop.BackdropError.Canceled])?
  >     }
  >     var no_args_storage: [1]str = ["5"]
  >     const child = process.spawn(backdrop.root(), "/bin/sleep", no_args_storage[0..1])?
  >     const wait_bd = backdrop.root().with_timeout(100000000)
  >     const waited = unsafe { process.wait(wait_bd, child) }
  >     if @is_error(waited) {
  >         fmt.println("wait deadline {}", [waited == backdrop.BackdropError.DeadlineExceeded])?
  >     }
  >     unsafe { child.kill(9) }?
  >     const reaped = unsafe { process.wait(backdrop.root(), child) }?
  >     fmt.println("reaped signal {}", [reaped])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run sleep_wait.va; echo exit=$?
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
  > const mem = @import("mem")
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     const path = "va-cancel-regular.txt"
  >     fs.write_file(bd, path, mem.bytes_from_str("hello regular"))?
  >     const pair = backdrop.with_cancel()
  >     const fired = pair.0
  >     const src = pair.1
  >     defer src.close()
  >     src.cancel()
  >     const file = fs.open(bd, path)?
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
  >     var reader = file.reader()
  >     const pair2 = backdrop.with_cancel()
  >     const fired2 = pair2.0
  >     const src2 = pair2.1
  >     defer src2.close()
  >     src2.cancel()
  >     const per_call = reader.read(fired2, buf[0..16])
  >     if @is_error(per_call) {
  >         fmt.println("reader per-call {}", [per_call == backdrop.BackdropError.Canceled])?
  >     }
  >     const n = reader.read(bd, buf[0..16])?
  >     fmt.println("regular read {}", [n])?
  >     _ = unsafe { file.close() }
  >     fs.remove(bd, path)?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run regular_fmt.va; echo exit=$?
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
  macos=0
  $ ../../src/main.exe check -t x86_64-windows-none stdin_deadline.va; echo windows=$?
  windows=0
  $ ../../src/main.exe check -t wasm32-wasi-none stdin_deadline.va; echo wasi=$?
  wasi=0
  $ cat > freestanding_bd.va <<'EOF'
  > const io = @import("io")
  > const backdrop = @import("backdrop")
  > fn main(): i32 {
  >     var in_buf: [4]u8 = [104, 105, 33, 33]
  >     var sr = io.slice_reader(in_buf[0..4])
  >     var r = sr.reader()
  >     var got: [4]u8
  >     const pair = backdrop.with_cancel()
  >     const fired = pair.0
  >     const src = pair.1
  >     src.cancel()
  >     const blocked = r.read_exact(fired, got[0..4])
  >     src.close()
  >     if !@is_error(blocked) { return 1 }
  >     const ok = r.read_exact(backdrop.root(), got[0..4])
  >     if @is_error(ok) { return 2 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check --freestanding freestanding_bd.va; echo freestanding=$?
  freestanding=0
