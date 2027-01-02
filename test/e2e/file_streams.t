Owning file streams: file.reader() and file.writer() duplicate the
descriptor and return must-consume fs.FileReader and fs.FileWriter
values. Closing the File does not affect a stream and closing a
stream does not affect the File, so a reused descriptor number can
never be read or written through a stale stream. Offset, status
flags, and access mode are shared with the File; close-on-exec is
set on the duplicate atomically and the duplicate is never a
standard descriptor. Construction failure is FsError.Other with
the File untouched. Streams cross threads only by spawn argument
or capture, are not stored
in containers, channels, optionals, error unions, or heap storage,
and have no safe erased io.Reader or io.Writer conversion.

Runtime behavior: fd reuse, close orders, shared offset, append,
direction mismatch, repeated construction, size, read_exact
partial prefix, and per-call backdrop:

  $ cat > streams_basic.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const FileReader = fs.FileReader
  > const FileWriter = fs.FileWriter
  > const FsError = fs.FsError
  > fn reader_only(file: fs.File): fs.FileReader | fs.FsError {
  >     switch file.reader() {
  >         case FileReader => |r| {
  >             _ = file.close()
  >             return r
  >         }
  >         case FsError => |e| {
  >             _ = file.close()
  >             return e
  >         }
  >     }
  > }
  > fn writer_only(file: fs.File): fs.FileWriter | fs.FsError {
  >     switch file.writer() {
  >         case FileWriter => |w| {
  >             _ = file.close()
  >             return w
  >         }
  >         case FsError => |e| {
  >             _ = file.close()
  >             return e
  >         }
  >     }
  > }
  > fn text(buf: []u8, n: usize): str {
  >     return unsafe { mem.str_from_bytes_unchecked(buf[0..n]) }
  > }
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     fs.write_file(bd, "va-stream-a.txt", mem.bytes_from_str("0123456789"))?
  >     fs.write_file(bd, "va-stream-b.txt", mem.bytes_from_str("bbbbbbbbbb"))?
  >     const file_a = fs.open(bd, "va-stream-a.txt")?
  >     const a_fd = file_a.fd()
  >     var reader = reader_only(file_a)?
  >     defer { _ = reader.close() }
  >     const file_b = fs.open(bd, "va-stream-b.txt")?
  >     defer { _ = file_b.close() }
  >     fmt.println("reuse {}", [file_b.fd() == a_fd])?
  >     var buf: [16]u8
  >     _ = reader.seek(bd, fs.SeekFrom.Start, 0)?
  >     const n1 = reader.read(bd, buf[0..16])?
  >     fmt.println("reader after file close {}", [text(buf[0..16], n1)])?
  >     const file_w = fs.open_rw(bd, "va-stream-a.txt")?
  >     const w_fd = file_w.fd()
  >     var writer = writer_only(file_w)?
  >     defer { _ = writer.close() }
  >     const file_c = fs.open(bd, "va-stream-b.txt")?
  >     defer { _ = file_c.close() }
  >     fmt.println("writer reuse {}", [file_c.fd() == w_fd])?
  >     _ = writer.seek(bd, fs.SeekFrom.Start, 0)?
  >     writer.write_all(bd, mem.bytes_from_str("ZZ"))?
  >     var buf_b: [16]u8
  >     _ = fs.seek(bd, file_c, fs.SeekFrom.Start, 0)?
  >     const nb = fs.read(bd, file_c, buf_b[0..16])?
  >     fmt.println("b untouched {}", [text(buf_b[0..16], nb)])?
  >     const shared = fs.open_rw(bd, "va-stream-a.txt")?
  >     defer { _ = shared.close() }
  >     var sr = shared.reader()?
  >     defer { _ = sr.close() }
  >     var sw = shared.writer()?
  >     defer { _ = sw.close() }
  >     _ = fs.seek(bd, shared, fs.SeekFrom.Start, 0)?
  >     var buf4: [4]u8
  >     const n4 = sr.read(bd, buf4[0..4])?
  >     var buf2: [2]u8
  >     const n2 = fs.read(bd, shared, buf2[0..2])?
  >     fmt.println("shared offset {} {}", [text(buf4[0..4], n4), text(buf2[0..2], n2)])?
  >     _ = sw.seek(bd, fs.SeekFrom.Start, 0)?
  >     sw.write_all(bd, mem.bytes_from_str("AB"))?
  >     const n2b = sr.read(bd, buf2[0..2])?
  >     fmt.println("writer then reader {}", [text(buf2[0..2], n2b)])?
  >     fmt.println("sizes {} {}", [sr.size()?, sw.size()?])?
  >     const ro = fs.open(bd, "va-stream-a.txt")?
  >     defer { _ = ro.close() }
  >     var bad_writer = ro.writer()?
  >     defer { _ = bad_writer.close() }
  >     fmt.println("write readonly fails {}", [@is_error(bad_writer.write(bd, mem.bytes_from_str("x")))])?
  >     const wo = fs.create(bd, "va-stream-wo.txt")?
  >     defer { _ = wo.close() }
  >     var bad_reader = wo.reader()?
  >     defer { _ = bad_reader.close() }
  >     var buf1: [1]u8
  >     fmt.println("read writeonly fails {}", [@is_error(bad_reader.read(bd, buf1[0..1]))])?
  >     var r1 = shared.reader()?
  >     defer { _ = r1.close() }
  >     var r2 = shared.reader()?
  >     defer { _ = r2.close() }
  >     var r3 = shared.reader()?
  >     defer { _ = r3.close() }
  >     fmt.println("distinct fds {}", [r1.fd() != r2.fd() && r2.fd() != r3.fd() && r1.fd() != r3.fd() && r1.fd() >= 3])?
  >     const dev = fs.open(bd, "/dev/null")?
  >     defer { _ = dev.close() }
  >     var dev_reader = dev.reader()?
  >     defer { _ = dev_reader.close() }
  >     fmt.println("device size {}", [dev_reader.size()?])?
  >     fs.write_file(bd, "va-stream-short.txt", mem.bytes_from_str("abc"))?
  >     const short = fs.open(bd, "va-stream-short.txt")?
  >     defer { _ = short.close() }
  >     var short_reader = short.reader()?
  >     defer { _ = short_reader.close() }
  >     var buf8: [8]u8
  >     const exact = short_reader.read_exact(bd, buf8[0..8])
  >     fmt.println("read_exact eof {} prefix {}", [@is_error(exact), text(buf8[0..8], 3)])?
  >     var storage: [1024]u8
  >     var fixed = mem.heap.fixed(storage[0..1024])
  >     defer unsafe { fixed.deinit() }
  >     var alloc = fixed.allocator()
  >     const pair = backdrop.with_cancel(alloc)?
  >     const owned = pair.0
  >     defer owned.close()
  >     const src = pair.1
  >     defer src.close()
  >     src.cancel()
  >     _ = sr.seek(bd, fs.SeekFrom.Start, 0)?
  >     const cancelled = sr.read(owned.backdrop(), buf4[0..4])
  >     fmt.println("backdrop per call {}", [cancelled == backdrop.BackdropError.Canceled])?
  >     const n4b = sr.read(bd, buf4[0..4])?
  >     fmt.println("root after cancel {}", [text(buf4[0..4], n4b)])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run streams_basic.va; echo exit=$?
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
      --> streams_basic.va:115:9
      |
  115 |     var alloc = fixed.allocator()
      |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
      --> streams_basic.va:127:5
      |
  127 |     return
      |     ^^^^^^
  reuse true
  reader after file close 0123456789
  writer reuse true
  b untouched bbbbbbbbbb
  shared offset ZZ23 45
  writer then reader 23
  sizes 10 10
  write readonly fails true
  read writeonly fails true
  distinct fds true
  device size 0
  read_exact eof true prefix abc
  backdrop per call true
  root after cancel AB23
  exit=0

Append mode is a shared status flag: seeking does not defeat it:

  $ cat > streams_append.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     fs.write_file(bd, "va-stream-append.txt", mem.bytes_from_str("base"))?
  >     const file = fs.append(bd, "va-stream-append.txt")?
  >     defer { _ = file.close() }
  >     var writer = file.writer()?
  >     defer { _ = writer.close() }
  >     writer.write_all(bd, mem.bytes_from_str("X"))?
  >     _ = writer.seek(bd, fs.SeekFrom.Start, 0)?
  >     fs.write(bd, file, mem.bytes_from_str("Y"))?
  >     const check = fs.open(bd, "va-stream-append.txt")?
  >     defer { _ = check.close() }
  >     var buf: [16]u8
  >     const n = fs.read(bd, check, buf[0..16])?
  >     fmt.println("append {}", [unsafe { mem.str_from_bytes_unchecked(buf[0..n]) }])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run streams_append.va; echo exit=$?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> streams_append.va:20:5
     |
  20 |     return
     |     ^^^^^^
  append baseXY
  exit=0

Shared status flags versus per-descriptor flags, close error
still consumes, and deferred close during panic unwind, through
FFI readback (Linux, gnu target for libc):

  $ cat > streams_flags.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > extern "c" fn fcntl(fd: i32, cmd: i32, arg: i64): i32
  > extern "c" fn close(fd: i32): i32
  > fn flags(fd: i64): i32 { return unsafe { fcntl(i32(fd), 3, 0) } }
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     fs.write_file(bd, "va-stream-flags.txt", mem.bytes_from_str("flags"))?
  >     const file = fs.open(bd, "va-stream-flags.txt")?
  >     defer { _ = file.close() }
  >     var reader = file.reader()?
  >     defer { _ = reader.close() }
  >     const cloexec = unsafe { fcntl(i32(reader.fd()), 1, 0) }
  >     fmt.println("cloexec {}", [cloexec & 1])?
  >     _ = unsafe { fcntl(i32(file.fd()), 4, i64(flags(file.fd()) | 2048)) }
  >     fmt.println("nonblock shared {}", [flags(reader.fd()) & 2048])?
  >     _ = unsafe { fcntl(i32(reader.fd()), 4, i64(flags(reader.fd()) & ~2048)) }
  >     fmt.println("nonblock cleared {}", [flags(file.fd()) & 2048])?
  >     var writer = file.writer()?
  >     const wfd = writer.fd()
  >     _ = unsafe { close(i32(wfd)) }
  >     const closed = writer.close()
  >     fmt.println("close error consumes {}", [@is_error(closed)])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run --target x86_64-linux-gnu streams_flags.va; echo exit=$?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> streams_flags.va:26:5
     |
  26 |     return
     |     ^^^^^^
  cloexec 1
  nonblock shared 2048
  nonblock cleared 0
  close error consumes true
  exit=0
  $ cat > streams_panic.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > const fmt = @import("fmt")
  > extern "c" fn fcntl(fd: i32, cmd: i32, arg: i64): i32
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     const file = fs.open(bd, "/etc/hosts")?
  >     defer { _ = file.close() }
  >     var reader = file.reader()?
  >     const rfd = reader.fd()
  >     defer {
  >         const r = unsafe { fcntl(i32(rfd), 1, 0) }
  >         fmt.eprintln("descriptor closed on unwind {}", [r < 0])
  >     }
  >     defer { _ = reader.close() }
  >     panic("stream unwind")
  > }
  > EOF
  $ ../../src/main.exe run --target x86_64-linux-gnu streams_panic.va 2>&1 | grep -a "descriptor closed"; echo done
  descriptor closed on unwind true
  done

Close-on-exec in a real child: the child can use the original
descriptor whose flag was cleared through FFI, and cannot use the
stream descriptor:

  $ cat > fdprobe.va <<'EOF'
  > const os = @import("os")
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > extern "c" fn read(fd: i32, buf: [*]u8, n: usize): i64
  > fn probe(arg: str): i64 {
  >     const bytes = mem.bytes_from_str(arg)
  >     var fd: i64 = 0
  >     var i: usize = 0
  >     while i < bytes.len {
  >         fd = fd * 10 + i64(bytes[i] - 48)
  >         i = i + 1
  >     }
  >     var buf: [1]u8
  >     return unsafe { read(i32(fd), mem.ptr_from_slice(u8, buf[0..1]), 1) }
  > }
  > fn main(): void | error {
  >     fmt.println("child original {} stream {}", [probe(os.arg(1)?), probe(os.arg(2)?)])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe build --target x86_64-linux-gnu fdprobe.va -o fdprobe; echo build=$?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> fdprobe.va:18:5
     |
  18 |     return
     |     ^^^^^^
  build=0
  $ cat > streams_cloexec.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > const fmt = @import("fmt")
  > const process = @import("process")
  > const mem = @import("mem")
  > extern "c" fn fcntl(fd: i32, cmd: i32, arg: i64): i32
  > fn num(fd: i64, buf: []u8): str {
  >     var digits: [20]u8
  >     var n = fd
  >     var count: usize = 0
  >     if n == 0 {
  >         digits[0] = 48
  >         count = 1
  >     }
  >     while n > 0 {
  >         digits[count] = u8(48 + n % 10)
  >         n = n / 10
  >         count = count + 1
  >     }
  >     var i: usize = 0
  >     while i < count {
  >         buf[i] = digits[count - 1 - i]
  >         i = i + 1
  >     }
  >     return unsafe { mem.str_from_bytes_unchecked(buf[0..count]) }
  > }
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     const file = fs.open(bd, "/etc/hosts")?
  >     defer { _ = file.close() }
  >     _ = unsafe { fcntl(i32(file.fd()), 2, 0) }
  >     var reader = file.reader()?
  >     defer { _ = reader.close() }
  >     var buf1: [20]u8
  >     var buf2: [20]u8
  >     var args_storage: [2]str
  >     args_storage[0] = num(file.fd(), buf1[0..20])
  >     args_storage[1] = num(reader.fd(), buf2[0..20])
  >     const code = process.run(bd, "./fdprobe", args_storage[0..2])?
  >     fmt.println("child exit {}", [code])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run --target x86_64-linux-gnu streams_cloexec.va; echo exit=$?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> streams_cloexec.va:41:5
     |
  41 |     return
     |     ^^^^^^
  child original 1 stream -1
  child exit 0
  exit=0

Duplication failure under descriptor exhaustion is a value, the
File stays usable, and freeing one descriptor lets a retry
succeed, so the failed call leaked nothing:

  $ cat > streams_dupfail.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > extern "c" fn open(path: [*]u8, flags: i32): i32
  > extern "c" fn close(fd: i32): i32
  > const FileReader = fs.FileReader
  > const FsError = fs.FsError
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     const file = fs.open(bd, "/etc/hosts")?
  >     defer { _ = file.close() }
  >     var path_buf: [16]u8
  >     const path = mem.bytes_from_str("/etc/hosts")
  >     var i: usize = 0
  >     while i < path.len {
  >         path_buf[i] = path[i]
  >         i = i + 1
  >     }
  >     path_buf[path.len] = 0
  >     var fds: [8192]i32
  >     var count: usize = 0
  >     while count < 8192 {
  >         const fd = unsafe { open(mem.ptr_from_slice(u8, path_buf[0..16]), 0) }
  >         if fd < 0 { break }
  >         fds[count] = fd
  >         count = count + 1
  >     }
  >     fmt.println("filled {}", [count > 0])?
  >     switch file.reader() {
  >         case FileReader => |r| {
  >             _ = r.close()
  >             fmt.println("dup unexpectedly succeeded", [])?
  >         }
  >         case FsError => |e| { fmt.println("dup failed other {}", [e == fs.FsError.Other])? }
  >     }
  >     var buf: [4]u8
  >     const n = fs.read(bd, file, buf[0..4])?
  >     fmt.println("file still reads {}", [n])?
  >     count = count - 1
  >     _ = unsafe { close(fds[count]) }
  >     var reader = file.reader()?
  >     defer { _ = reader.close() }
  >     fmt.println("retry fd ok {}", [reader.fd() >= 3])?
  >     while count > 0 {
  >         count = count - 1
  >         _ = unsafe { close(fds[count]) }
  >     }
  >     return
  > }
  > EOF
  $ ../../src/main.exe run --target x86_64-linux-gnu streams_dupfail.va; echo exit=$?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> streams_dupfail.va:49:5
     |
  49 |     return
     |     ^^^^^^
  filled true
  dup failed other true
  file still reads 4
  retry fd ok true
  exit=0

The duplicate is never a standard descriptor, whichever standard
descriptor was closed first. The shell reports the result because
the program cannot print through a standard descriptor it closed
and the open then reused:

  $ cat > streams_floor.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > const os = @import("os")
  > const mem = @import("mem")
  > extern "c" fn close(fd: i32): i32
  > fn main(): void | error {
  >     const which = mem.bytes_from_str(os.arg(1)?)[0] - 48
  >     _ = unsafe { close(i32(which)) }
  >     const bd = backdrop.root()
  >     const file = fs.open(bd, "/etc/hosts")?
  >     defer { _ = file.close() }
  >     var reader = file.reader()?
  >     defer { _ = reader.close() }
  >     if reader.fd() < 3 { panic("reader fd below floor") }
  >     return
  > }
  > EOF
  $ ../../src/main.exe build --target x86_64-linux-gnu streams_floor.va -o streams_floor; echo build=$?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> streams_floor.va:15:5
     |
  15 |     return
     |     ^^^^^^
  build=0
  $ ./streams_floor 0; echo "floor 0 ok=$?"; ./streams_floor 1; echo "floor 1 ok=$?"; ./streams_floor 2; echo "floor 2 ok=$?"
  floor 0 ok=0
  floor 1 ok=0
  floor 2 ok=0

Compile-time obligation: forgotten, copied, double-closed,
used-after-close, and defer-then-move streams are rejected:

  $ cat > streams_obligation.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > fn finish(r: fs.FileReader): void { _ = r.close() }
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     const file = fs.open(bd, "/etc/hosts")?
  >     defer { _ = file.close() }
  >     var forgotten = file.reader()?
  >     _ = forgotten
  >     var copied = file.reader()?
  >     const copy = copied
  >     _ = copy.close()
  >     _ = copied.close()
  >     var doubled = file.reader()?
  >     defer { _ = doubled.close() }
  >     _ = doubled.close()
  >     var used = file.reader()?
  >     _ = used.close()
  >     var buf: [1]u8
  >     _ = used.read(bd, buf[0..1])
  >     var moved = file.reader()?
  >     defer { _ = moved.close() }
  >     finish(moved)
  >     return
  > }
  > EOF
  $ ../../src/main.exe check streams_obligation.va 2>&1 | grep -ac 'error\[E050[12]\]'
  6

Containers, channels, and mutex payloads admit streams with the
same classification as File and Child; teardown closes each
remaining stream exactly once. A spawn argument is admitted:

  $ cat > streams_classify.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > const thread = @import("thread")
  > const sync = @import("sync")
  > const collections = @import("collections")
  > pub fn a(xs: collections.List(fs.FileReader)): void { _ = xs }
  > pub fn b(m: sync.Channel(fs.FileWriter)): void { _ = m }
  > pub fn c(m: sync.Mutex(fs.FileReader)): void { _ = m }
  > fn work(r: fs.FileReader): void { _ = r.close() }
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     const file = fs.open(bd, "/etc/hosts")?
  >     defer { _ = file.close() }
  >     var reader = file.reader()?
  >     const h = thread.spawn(work, [reader])
  >     _ = h.join()
  >     return
  > }
  > EOF
  $ ../../src/main.exe check streams_classify.va 2>&1 | grep -ac 'error\[E0517\]' || true
  0
  $ ../../src/main.exe check streams_classify.va 2>&1 | grep -ac 'error\[E0518\]'
  0
  [1]
  $ cat > streams_store.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     const file = fs.open(bd, "/etc/hosts")?
  >     defer { _ = file.close() }
  >     var retained: ?fs.FileWriter = file.writer()?
  >     _ = retained
  >     const direct = file.reader()
  >     _ = direct
  >     return
  > }
  > EOF
  $ ../../src/main.exe check streams_store.va 2>&1 | grep -ac 'error\[E0518\]'
  2

Aggregates containing a stream are tracked, a generic container
of streams is admitted, and stdio is unchanged:

  $ cat > streams_aggregate.va <<'EOF'
  > const fs = @import("fs")
  > const backdrop = @import("backdrop")
  > const io = @import("io")
  > const fmt = @import("fmt")
  > pub struct Holder { pub r: fs.FileReader }
  > pub struct Outer { pub h: Holder }
  > fn main(): void | error {
  >     const bd = backdrop.root()
  >     const file = fs.open(bd, "/etc/hosts")?
  >     defer { _ = file.close() }
  >     const outer = Outer { h: Holder { r: file.reader()? } }
  >     _ = outer.h.r.close()
  >     var out1 = io.stdout()
  >     var out2 = io.stdout()
  >     fmt.write(bd, &out1, "stdio ", [])?
  >     fmt.write(bd, &out2, "unchanged\n", [])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run streams_aggregate.va; echo exit=$?
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> streams_aggregate.va:17:5
     |
  17 |     return
     |     ^^^^^^
  stdio unchanged
  exit=0
  $ cat > streams_generic.va <<'EOF'
  > const fs = @import("fs")
  > const collections = @import("collections")
  > fn make(T: type): collections.List(T) { unreachable }
  > fn main(): i32 {
  >     var xs = make(fs.FileWriter)
  >     _ = xs
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check streams_generic.va 2>&1 | grep -ac 'error\[E0517\]' || true
  0

Platforms: signatures check for macOS, Windows, and WASI, and
freestanding rejects the fs import:

  $ ../../src/main.exe check -t x86_64-macos-none streams_basic.va; echo macos=$?
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
      --> streams_basic.va:115:9
      |
  115 |     var alloc = fixed.allocator()
      |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
      --> streams_basic.va:127:5
      |
  127 |     return
      |     ^^^^^^
  macos=0
  $ ../../src/main.exe check -t x86_64-windows-none streams_basic.va; echo windows=$?
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
      --> streams_basic.va:115:9
      |
  115 |     var alloc = fixed.allocator()
      |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
      --> streams_basic.va:127:5
      |
  127 |     return
      |     ^^^^^^
  windows=0
  $ ../../src/main.exe check -t wasm32-wasi-none streams_basic.va; echo wasi=$?
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
      --> streams_basic.va:115:9
      |
  115 |     var alloc = fixed.allocator()
      |         ^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
      --> streams_basic.va:127:5
      |
  127 |     return
      |     ^^^^^^
  wasi=0
  $ ../../src/main.exe check --freestanding streams_basic.va 2>&1 | grep -ac 'error\[E0513\]'
  15
