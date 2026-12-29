(* Hosted fmt/io runtime: fd writes plus value formatting for the
   fmt.print family. Status 0 is success, 1 is an IoError. fd -1 is
   io.sink(). No libc: raw write syscall / WriteFile, like __va_write. *)
open Va_base

(* On 32-bit targets a template [sext i32 %x to i32] is not a valid
   cast; rewrite same-width sign extensions as an add of zero. *)
let fix_same_width_casts text =
  let needle = "sext i32 %" in
  let n = String.length text and m = String.length needle in
  let buf = Buffer.create n in
  let rec go i =
    if i >= n then Buffer.contents buf
    else if i + m <= n && String.sub text i m = needle then (
      match String.index_from_opt text (i + m) ' ' with
      | Some j when j + 8 <= n && String.sub text j 8 = " to i32\n" ->
          Buffer.add_string buf "add i32 %";
          Buffer.add_string buf (String.sub text (i + m) (j - i - m));
          Buffer.add_string buf ", 0\n";
          go (j + 8)
      | _ ->
          Buffer.add_char buf text.[i];
          go (i + 1))
    else (
      Buffer.add_char buf text.[i];
      go (i + 1))
  in
  go 0

let emit_raw (t : Target.t) ~(syscall : (string * string * int * bool) option) =
  let bits = t.ptr_bits in
  let write_fd =
    match t.os with
    | Target.Windows ->
        Printf.sprintf
          {|
define i32 @__va_write_raw(i32 %%fd, ptr %%p, i%d %%n) {
entry:
  %%sink = icmp slt i32 %%fd, 0
  br i1 %%sink, label %%ok, label %%check
check:
  %%empty = icmp eq i%d %%n, 0
  br i1 %%empty, label %%ok, label %%go
go:
  %%iserr = icmp eq i32 %%fd, 2
  %%handle_id = select i1 %%iserr, i32 -12, i32 -11
  %%h = call ptr @GetStdHandle(i32 %%handle_id)
  br label %%loop
loop:
  %%off = phi i%d [0, %%go], [%%next_off, %%advance]
  %%remaining = sub i%d %%n, %%off
  %%done = icmp eq i%d %%remaining, 0
  br i1 %%done, label %%ok, label %%write
write:
  %%cur = getelementptr i8, ptr %%p, i%d %%off
  %%chunk64 = icmp ugt i%d %%remaining, 1073741824
  %%chunk = select i1 %%chunk64, i%d 1073741824, i%d %%remaining
  %%chunk32 = trunc i%d %%chunk to i32
  %%written = alloca i32
  %%okcall = call i32 @WriteFile(ptr %%h, ptr %%cur, i32 %%chunk32, ptr %%written, ptr null)
  %%failed = icmp eq i32 %%okcall, 0
  br i1 %%failed, label %%err, label %%advance
advance:
  %%w32 = load i32, ptr %%written
  %%w = sext i32 %%w32 to i%d
  %%zero_w = icmp eq i%d %%w, 0
  %%next_off = add i%d %%off, %%w
  br i1 %%zero_w, label %%err, label %%loop
ok:
  ret i32 0
err:
  ret i32 1
}
|}
          bits bits bits bits bits bits bits bits bits bits bits bits bits
    | Target.Linux | Target.Macos | Target.Freebsd | Target.Wasi
    | Target.Freestanding -> (
        match syscall with
        | Some (asm, constraints, write_nr, true) ->
            Printf.sprintf
              {|
define i32 @__va_write_raw(i32 %%fd, ptr %%p, i%d %%n) {
entry:
  %%sink = icmp slt i32 %%fd, 0
  br i1 %%sink, label %%ok, label %%check
check:
  %%empty = icmp eq i%d %%n, 0
  br i1 %%empty, label %%ok, label %%go
go:
  %%fd64 = sext i32 %%fd to i64
  br label %%loop
loop:
  %%off = phi i64 [0, %%go], [%%next_off, %%advance], [%%off, %%write]
  %%remaining = sub i64 %%n, %%off
  %%done = icmp eq i64 %%remaining, 0
  br i1 %%done, label %%ok, label %%write
write:
  %%cur = getelementptr i8, ptr %%p, i64 %%off
  %%written = call i64 asm sideeffect %S, %S(i64 %d, i64 %%fd64, ptr %%cur, i64 %%remaining)
  %%intr = icmp eq i64 %%written, -4
  br i1 %%intr, label %%loop, label %%check_w
check_w:
  %%bad = icmp sle i64 %%written, 0
  br i1 %%bad, label %%err, label %%advance
advance:
  %%next_off = add i64 %%off, %%written
  br label %%loop
ok:
  ret i32 0
err:
  ret i32 1
}
|}
              bits bits asm constraints write_nr
        | Some (asm, constraints, write_nr, false) ->
            Printf.sprintf
              {|
define i32 @__va_write_raw(i32 %%fd, ptr %%p, i%d %%n) {
entry:
  %%sink = icmp slt i32 %%fd, 0
  br i1 %%sink, label %%ok, label %%check
check:
  %%empty = icmp eq i%d %%n, 0
  br i1 %%empty, label %%ok, label %%go
go:
  br label %%loop
loop:
  %%off = phi i32 [0, %%go], [%%next_off, %%advance], [%%off, %%write]
  %%remaining = sub i32 %%n, %%off
  %%done = icmp eq i32 %%remaining, 0
  br i1 %%done, label %%ok, label %%write
write:
  %%cur = getelementptr i8, ptr %%p, i32 %%off
  %%written = call i32 asm sideeffect %S, %S(i32 %d, i32 %%fd, ptr %%cur, i32 %%remaining)
  %%intr = icmp eq i32 %%written, -4
  br i1 %%intr, label %%loop, label %%check_w
check_w:
  %%bad = icmp sle i32 %%written, 0
  br i1 %%bad, label %%err, label %%advance
advance:
  %%next_off = add i32 %%off, %%written
  br label %%loop
ok:
  ret i32 0
err:
  ret i32 1
}
|}
              bits bits asm constraints write_nr
        | None ->
            Printf.sprintf
              {|
define i32 @__va_write_raw(i32 %%fd, ptr %%p, i%d %%n) {
entry:
  %%sink = icmp slt i32 %%fd, 0
  br i1 %%sink, label %%ok, label %%err
ok:
  ret i32 0
err:
  ret i32 1
}
|}
              bits)
  in
  let flush_libc =
    match (t.arch, t.os) with
    | Target.X86_64, Target.Linux ->
        {|
declare extern_weak void @ex|} ^ "it"
        ^ {|(i32)

define void @__va_flush_libc(i32 %status) {
entry:
  %flush_status = call i32 @__va_host_stdout_flush()
  %present = icmp ne ptr @ex|}
        ^ "it"
        ^ {|, null
  br i1 %present, label %check_fs, label %done
check_fs:
  %saved = load i64, ptr @__va_libc_fs
  %has_fs = icmp ne i64 %saved, 0
  br i1 %has_fs, label %restore, label %go
restore:
  %ignored = call i64 asm sideeffect "mov $$158, %eax\0A\09mov $$4098, %edi\0A\09syscall", "={rax},{rsi},~{rdi},~{rcx},~{r11},~{memory}"(i64 %saved)
  br label %go
go:
  call void @ex|}
        ^ "it" ^ {|(i32 %status)
  br label %done
done:
  ret void
}
|}
    | _ -> (
        match t.os with
        | Target.Windows | Target.Wasi | Target.Freestanding ->
            {|
define void @__va_flush_libc(i32 %status) {
entry:
  %flush_status = call i32 @__va_host_stdout_flush()
  ret void
}
|}
        | Target.Linux | Target.Macos | Target.Freebsd ->
            {|
declare extern_weak void @ex|} ^ "it"
            ^ {|(i32)

define void @__va_flush_libc(i32 %status) {
entry:
  %flush_status = call i32 @__va_host_stdout_flush()
  %present = icmp ne ptr @ex|}
            ^ "it"
            ^ {|, null
  br i1 %present, label %go, label %done
go:
  call void @ex|}
            ^ "it" ^ {|(i32 %status)
  br label %done
done:
  ret void
}
|})
  in
  (match t.os with
    | Target.Windows ->
        "@_fltused = global i32 0\n"
        ^ "define void @__chkstk() {\nentry:\n  ret void\n}\n"
    | Target.Linux | Target.Macos | Target.Freebsd | Target.Wasi
    | Target.Freestanding ->
        "")
  ^ write_fd ^ flush_libc
  ^ (let futex =
       t.os = Target.Linux
       && (t.arch = Target.X86_64 || t.arch = Target.Aarch64)
       && not t.freestanding
     in
     (* Three-state futex lock, as in the host allocator lock: 0 free,
        1 held with no waiters, 2 held with waiters. Unlock only pays
        the futex wake syscall when a waiter actually exists; the
        previous two-state version woke unconditionally, costing one
        syscall per synchronized println. Without a futex the same
        states still work as a spin lock. *)
     "@__va_fmt_lock_word = internal global i32 0\n"
     ^ "define void @__va_fmt_lock() {\nentry:\n"
     ^ "  %pair = cmpxchg ptr @__va_fmt_lock_word, i32 0, i32 1 acquire \
        monotonic, align 4\n" ^ "  %got = extractvalue { i32, i1 } %pair, 1\n"
     ^ "  br i1 %got, label %out, label %slow\nslow:\n"
     ^ "  %old = atomicrmw xchg ptr @__va_fmt_lock_word, i32 2 acquire, align 4\n"
     ^ "  %free = icmp eq i32 %old, 0\n"
     ^ "  br i1 %free, label %out, label %wait\nwait:\n"
     ^ (if futex then
          "  call void @__va_futex_wait(ptr @__va_fmt_lock_word, i32 2)\n"
        else "")
     ^ "  br label %slow\nout:\n  ret void\n}\n"
     ^ "define void @__va_fmt_unlock() {\nentry:\n"
     ^ "  %old = atomicrmw xchg ptr @__va_fmt_lock_word, i32 0 acq_rel, align 4\n"
     ^ (if futex then
          "  %waiters = icmp eq i32 %old, 2\n"
          ^ "  br i1 %waiters, label %wake, label %out\nwake:\n"
          ^ "  call void @__va_futex_wake(ptr @__va_fmt_lock_word)\n"
          ^ "  br label %out\nout:\n"
        else "")
     ^ "  ret void\n}\n")
  ^ (let futex =
       t.os = Target.Linux
       && (t.arch = Target.X86_64 || t.arch = Target.Aarch64)
       && not t.freestanding
     in
     (* Buffered stdout: line-buffered on a terminal, block-buffered
        otherwise. Stderr and other fds stay unbuffered. The buffer
        is flushed on normal and error exit (through
        __va_flush_libc), before a panic message, when full, on a
        newline to a terminal, and by an explicit io flush. Raw fd
        writes that bypass this layer can overtake buffered bytes;
        flush first when ordering against them matters. *)
     Printf.sprintf
       {|
@__va_stdout_buf = internal global [8192 x i8] zeroinitializer
@__va_stdout_len = internal global i%d 0
@__va_stdout_mode = internal global i32 -1
@__va_stdout_lock_word = internal global i32 0
define void @__va_stdout_lock() {
entry:
  %%pair = cmpxchg ptr @__va_stdout_lock_word, i32 0, i32 1 acquire monotonic, align 4
  %%got = extractvalue { i32, i1 } %%pair, 1
  br i1 %%got, label %%out, label %%slow
slow:
  %%old = atomicrmw xchg ptr @__va_stdout_lock_word, i32 2 acquire, align 4
  %%free = icmp eq i32 %%old, 0
  br i1 %%free, label %%out, label %%wait
wait:
%s  br label %%slow
out:
  ret void
}
define void @__va_stdout_unlock() {
entry:
  %%old = atomicrmw xchg ptr @__va_stdout_lock_word, i32 0 acq_rel, align 4
%s  ret void
}
define i32 @__va_host_stdout_flush_locked() {
entry:
  %%len = load i%d, ptr @__va_stdout_len
  %%empty = icmp eq i%d %%len, 0
  br i1 %%empty, label %%ok, label %%go
go:
  %%status = call i32 @__va_write_raw(i32 1, ptr @__va_stdout_buf, i%d %%len)
  store i%d 0, ptr @__va_stdout_len
  ret i32 %%status
ok:
  ret i32 0
}
define i32 @__va_host_stdout_flush() {
entry:
  call void @__va_stdout_lock()
  %%status = call i32 @__va_host_stdout_flush_locked()
  call void @__va_stdout_unlock()
  ret i32 %%status
}
define i32 @__va_stdout_write(ptr %%p, i%d %%n) {
entry:
  %%isnull = icmp eq ptr %%p, null
  br i1 %%isnull, label %%empty, label %%lock
empty:
  ret i32 0
lock:
  call void @__va_stdout_lock()
  %%mode0 = load i32, ptr @__va_stdout_mode
  %%unknown = icmp eq i32 %%mode0, -1
  br i1 %%unknown, label %%detect, label %%have_mode
detect:
  %%istty = call i1 @__va_stdout_isatty()
  %%detected = select i1 %%istty, i32 1, i32 0
  store i32 %%detected, ptr @__va_stdout_mode
  br label %%have_mode
have_mode:
  %%mode = load i32, ptr @__va_stdout_mode
  %%big = icmp uge i%d %%n, 8192
  br i1 %%big, label %%big_flush, label %%check_fit
big_flush:
  %%bf = call i32 @__va_host_stdout_flush_locked()
  %%bf_bad = icmp ne i32 %%bf, 0
  br i1 %%bf_bad, label %%fail_bf, label %%big_write
fail_bf:
  call void @__va_stdout_unlock()
  ret i32 %%bf
big_write:
  %%bw = call i32 @__va_write_raw(i32 1, ptr %%p, i%d %%n)
  call void @__va_stdout_unlock()
  ret i32 %%bw
check_fit:
  %%len = load i%d, ptr @__va_stdout_len
  %%total = add i%d %%len, %%n
  %%overflow = icmp ugt i%d %%total, 8192
  br i1 %%overflow, label %%flush_first, label %%append
flush_first:
  %%ff = call i32 @__va_host_stdout_flush_locked()
  %%ff_bad = icmp ne i32 %%ff, 0
  br i1 %%ff_bad, label %%fail_ff, label %%append
fail_ff:
  call void @__va_stdout_unlock()
  ret i32 %%ff
append:
  %%cur = load i%d, ptr @__va_stdout_len
  %%dst = getelementptr i8, ptr @__va_stdout_buf, i%d %%cur
  call void @llvm.memcpy.p0.p0.i%d(ptr %%dst, ptr %%p, i%d %%n, i1 false)
  %%new_len = add i%d %%cur, %%n
  store i%d %%new_len, ptr @__va_stdout_len
  %%tty = icmp eq i32 %%mode, 1
  br i1 %%tty, label %%scan, label %%done_ok
scan:
  br label %%scan_loop
scan_loop:
  %%i = phi i%d [0, %%scan], [%%next_i, %%scan_next]
  %%at_end = icmp uge i%d %%i, %%n
  br i1 %%at_end, label %%done_ok, label %%scan_body
scan_body:
  %%slot = getelementptr i8, ptr %%p, i%d %%i
  %%c = load i8, ptr %%slot
  %%is_nl = icmp eq i8 %%c, 10
  br i1 %%is_nl, label %%line_flush, label %%scan_next
scan_next:
  %%next_i = add i%d %%i, 1
  br label %%scan_loop
line_flush:
  %%lf = call i32 @__va_host_stdout_flush_locked()
  call void @__va_stdout_unlock()
  ret i32 %%lf
done_ok:
  call void @__va_stdout_unlock()
  ret i32 0
}
|}
       bits
       (if futex then
          "  call void @__va_futex_wait(ptr @__va_stdout_lock_word, i32 2)\n"
        else "")
       (if futex then
          "  %waiters = icmp eq i32 %old, 2\n"
          ^ "  br i1 %waiters, label %wake, label %out\nwake:\n"
          ^ "  call void @__va_futex_wake(ptr @__va_stdout_lock_word)\n"
          ^ "  br label %out\nout:\n"
        else "")
       bits bits bits bits bits bits bits bits bits bits bits bits bits bits
       bits bits bits bits bits bits)
  ^ Printf.sprintf
      {|
define i32 @__va_fmt_str(i32 %%fd, ptr %%p, i%d %%n) {
entry:
  %%isnull = icmp eq ptr %%p, null
  br i1 %%isnull, label %%empty, label %%go
empty:
  ret i32 0
go:
  %%status = call i32 @__va_write_fd(i32 %%fd, ptr %%p, i%d %%n)
  ret i32 %%status
}

define i32 @__va_fmt_pad(i32 %%fd, i32 %%count, i8 %%ch) {
entry:
  %%buf = alloca [64 x i8]
  br label %%loop
loop:
  %%i = phi i32 [0, %%entry], [%%next_i, %%body]
  %%done = icmp sge i32 %%i, %%count
  br i1 %%done, label %%write, label %%body
body:
  %%slot = getelementptr [64 x i8], ptr %%buf, i64 0, i32 %%i
  store i8 %%ch, ptr %%slot
  %%next_i = add i32 %%i, 1
  br label %%loop
write:
  %%clamped = icmp sgt i32 %%count, 64
  %%n32 = select i1 %%clamped, i32 64, i32 %%count
  %%n = sext i32 %%n32 to i%d
  %%status = call i32 @__va_write_fd(i32 %%fd, ptr %%buf, i%d %%n)
  ret i32 %%status
}

define i32 @__va_fmt_uint_core(i32 %%fd, i64 %%val, i32 %%base, i32 %%upper, i32 %%width, i32 %%zero, i32 %%sign) {
entry:
  %%buf = alloca [64 x i8]
  %%base64 = sext i32 %%base to i64
  %%upper_flag = icmp ne i32 %%upper, 0
  br label %%digits
digits:
  %%v = phi i64 [%%val, %%entry], [%%quot, %%digit]
  %%pos = phi i32 [64, %%entry], [%%next_pos, %%digit]
  %%rem = urem i64 %%v, %%base64
  %%quot = udiv i64 %%v, %%base64
  %%rem32 = trunc i64 %%rem to i32
  %%is_alpha = icmp uge i32 %%rem32, 10
  %%digit_num = add i32 %%rem32, 48
  %%alpha_base = select i1 %%upper_flag, i32 55, i32 87
  br label %%digit
digit:
  %%digit_alpha = add i32 %%rem32, %%alpha_base
  %%digit_val = select i1 %%is_alpha, i32 %%digit_alpha, i32 %%digit_num
  %%digit8 = trunc i32 %%digit_val to i8
  %%next_pos = sub i32 %%pos, 1
  %%slot = getelementptr [64 x i8], ptr %%buf, i64 0, i32 %%next_pos
  store i8 %%digit8, ptr %%slot
  %%more = icmp ne i64 %%quot, 0
  br i1 %%more, label %%digits, label %%pad
pad:
  %%digit_count = sub i32 64, %%next_pos
  %%total = add i32 %%digit_count, %%sign
  %%pad_count = sub i32 %%width, %%total
  %%need_pad = icmp sgt i32 %%pad_count, 0
  %%zero_flag = icmp ne i32 %%zero, 0
  %%space_pad = and i1 %%need_pad, %%zero_flag
  %%do_space = icmp eq i1 %%space_pad, false
  br i1 %%need_pad, label %%pad_kind, label %%sign_out
pad_kind:
  br i1 %%zero_flag, label %%sign_out, label %%spaces
spaces:
  %%s1 = call i32 @__va_fmt_pad(i32 %%fd, i32 %%pad_count, i8 32)
  br label %%sign_out
sign_out:
  %%status1 = phi i32 [0, %%pad], [0, %%pad_kind], [%%s1, %%spaces]
  %%has_sign = icmp ne i32 %%sign, 0
  br i1 %%has_sign, label %%minus, label %%zeros
minus:
  %%minus_buf = alloca i8
  store i8 45, ptr %%minus_buf
  %%s2 = call i32 @__va_write_fd(i32 %%fd, ptr %%minus_buf, i%d 1)
  br label %%zeros
zeros:
  %%status2 = phi i32 [%%status1, %%sign_out], [%%s2, %%minus]
  br i1 %%need_pad, label %%zero_kind, label %%digits_out
zero_kind:
  br i1 %%zero_flag, label %%zero_pad, label %%digits_out
zero_pad:
  %%s3 = call i32 @__va_fmt_pad(i32 %%fd, i32 %%pad_count, i8 48)
  br label %%digits_out
digits_out:
  %%status3 = phi i32 [%%status2, %%zeros], [%%status2, %%zero_kind], [%%s3, %%zero_pad]
  %%start = getelementptr [64 x i8], ptr %%buf, i64 0, i32 %%next_pos
  %%count = sext i32 %%digit_count to i%d
  %%s4 = call i32 @__va_write_fd(i32 %%fd, ptr %%start, i%d %%count)
  %%status = or i32 %%status3, %%s4
  ret i32 %%status
}

define i32 @__va_fmt_u64(i32 %%fd, i64 %%val, i32 %%base, i32 %%upper, i32 %%width, i32 %%zero) {
entry:
  %%status = call i32 @__va_fmt_uint_core(i32 %%fd, i64 %%val, i32 %%base, i32 %%upper, i32 %%width, i32 %%zero, i32 0)
  ret i32 %%status
}

define i32 @__va_fmt_i64(i32 %%fd, i64 %%val, i32 %%base, i32 %%upper, i32 %%width, i32 %%zero) {
entry:
  %%neg = icmp slt i64 %%val, 0
  %%mag = sub i64 0, %%val
  %%abs_val = select i1 %%neg, i64 %%mag, i64 %%val
  %%sign = select i1 %%neg, i32 1, i32 0
  %%status = call i32 @__va_fmt_uint_core(i32 %%fd, i64 %%abs_val, i32 %%base, i32 %%upper, i32 %%width, i32 %%zero, i32 %%sign)
  ret i32 %%status
}

define i32 @__va_fmt_bool(i32 %%fd, i1 %%val) {
entry:
  br i1 %%val, label %%yes, label %%no
yes:
  %%s1 = call i32 @__va_write_fd(i32 %%fd, ptr @__va_str_true, i%d 4)
  ret i32 %%s1
no:
  %%s2 = call i32 @__va_write_fd(i32 %%fd, ptr @__va_str_false, i%d 5)
  ret i32 %%s2
}

define i32 @__va_fmt_char(i32 %%fd, i32 %%cp) {
entry:
  %%buf = alloca [4 x i8]
  %%valid = icmp ule i32 %%cp, 1114111
  %%cp2 = select i1 %%valid, i32 %%cp, i32 63
  %%one = icmp ult i32 %%cp2, 128
  br i1 %%one, label %%b1, label %%check2
b1:
  %%c1 = trunc i32 %%cp2 to i8
  %%slot1 = getelementptr [4 x i8], ptr %%buf, i64 0, i64 0
  store i8 %%c1, ptr %%slot1
  %%s1 = call i32 @__va_write_fd(i32 %%fd, ptr %%buf, i%d 1)
  ret i32 %%s1
check2:
  %%two = icmp ult i32 %%cp2, 2048
  br i1 %%two, label %%b2, label %%check3
b2:
  %%hi2 = lshr i32 %%cp2, 6
  %%lead2 = or i32 %%hi2, 192
  %%lead2_8 = trunc i32 %%lead2 to i8
  %%slot20 = getelementptr [4 x i8], ptr %%buf, i64 0, i64 0
  store i8 %%lead2_8, ptr %%slot20
  %%lo2 = and i32 %%cp2, 63
  %%cont2 = or i32 %%lo2, 128
  %%cont2_8 = trunc i32 %%cont2 to i8
  %%slot21 = getelementptr [4 x i8], ptr %%buf, i64 0, i64 1
  store i8 %%cont2_8, ptr %%slot21
  %%s2 = call i32 @__va_write_fd(i32 %%fd, ptr %%buf, i%d 2)
  ret i32 %%s2
check3:
  %%three = icmp ult i32 %%cp2, 65536
  br i1 %%three, label %%b3, label %%b4
b3:
  %%hi3 = lshr i32 %%cp2, 12
  %%lead3 = or i32 %%hi3, 224
  %%lead3_8 = trunc i32 %%lead3 to i8
  %%slot30 = getelementptr [4 x i8], ptr %%buf, i64 0, i64 0
  store i8 %%lead3_8, ptr %%slot30
  %%mid3 = lshr i32 %%cp2, 6
  %%mid3m = and i32 %%mid3, 63
  %%cont30 = or i32 %%mid3m, 128
  %%cont30_8 = trunc i32 %%cont30 to i8
  %%slot31 = getelementptr [4 x i8], ptr %%buf, i64 0, i64 1
  store i8 %%cont30_8, ptr %%slot31
  %%lo3 = and i32 %%cp2, 63
  %%cont31 = or i32 %%lo3, 128
  %%cont31_8 = trunc i32 %%cont31 to i8
  %%slot32 = getelementptr [4 x i8], ptr %%buf, i64 0, i64 2
  store i8 %%cont31_8, ptr %%slot32
  %%s3 = call i32 @__va_write_fd(i32 %%fd, ptr %%buf, i%d 3)
  ret i32 %%s3
b4:
  %%hi4 = lshr i32 %%cp2, 18
  %%lead4 = or i32 %%hi4, 240
  %%lead4_8 = trunc i32 %%lead4 to i8
  %%slot40 = getelementptr [4 x i8], ptr %%buf, i64 0, i64 0
  store i8 %%lead4_8, ptr %%slot40
  %%mid4 = lshr i32 %%cp2, 12
  %%mid4m = and i32 %%mid4, 63
  %%cont40 = or i32 %%mid4m, 128
  %%cont40_8 = trunc i32 %%cont40 to i8
  %%slot41 = getelementptr [4 x i8], ptr %%buf, i64 0, i64 1
  store i8 %%cont40_8, ptr %%slot41
  %%mid42 = lshr i32 %%cp2, 6
  %%mid42m = and i32 %%mid42, 63
  %%cont41 = or i32 %%mid42m, 128
  %%cont41_8 = trunc i32 %%cont41 to i8
  %%slot42 = getelementptr [4 x i8], ptr %%buf, i64 0, i64 2
  store i8 %%cont41_8, ptr %%slot42
  %%lo4 = and i32 %%cp2, 63
  %%cont42 = or i32 %%lo4, 128
  %%cont42_8 = trunc i32 %%cont42 to i8
  %%slot43 = getelementptr [4 x i8], ptr %%buf, i64 0, i64 3
  store i8 %%cont42_8, ptr %%slot43
  %%s4 = call i32 @__va_write_fd(i32 %%fd, ptr %%buf, i%d 4)
  ret i32 %%s4
}

define i32 @__va_fmt_f64(i32 %%fd, double %%val, i32 %%precision) {
entry:
  %%is_nan = fcmp uno double %%val, 0.000000e+00
  br i1 %%is_nan, label %%nan, label %%check_inf
nan:
  %%sn = call i32 @__va_write_fd(i32 %%fd, ptr @__va_str_nan, i%d 3)
  ret i32 %%sn
check_inf:
  %%is_inf = fcmp oeq double %%val, 0x7FF0000000000000
  %%is_ninf = fcmp oeq double %%val, 0xFFF0000000000000
  %%any_inf = or i1 %%is_inf, %%is_ninf
  br i1 %%any_inf, label %%inf, label %%finite
inf:
  br i1 %%is_ninf, label %%ninf, label %%pinf
pinf:
  %%si = call i32 @__va_write_fd(i32 %%fd, ptr @__va_str_inf, i%d 3)
  ret i32 %%si
ninf:
  %%sni = call i32 @__va_write_fd(i32 %%fd, ptr @__va_str_ninf, i%d 4)
  ret i32 %%sni
finite:
  %%neg = fcmp olt double %%val, 0.000000e+00
  %%abs_val = select i1 %%neg, double 0.000000e+00, double %%val
  %%abs2 = fsub double %%abs_val, %%val
  %%magnitude = select i1 %%neg, double %%abs2, double %%val
  %%prec_default = icmp slt i32 %%precision, 0
  %%prec = select i1 %%prec_default, i32 6, i32 %%precision
  %%prec_clamped = icmp sgt i32 %%prec, 15
  %%prec2 = select i1 %%prec_clamped, i32 15, i32 %%prec
  br label %%scale
scale:
  %%i = phi i32 [0, %%finite], [%%next_i, %%scale_body]
  %%factor = phi double [1.000000e+00, %%finite], [%%next_factor, %%scale_body]
  %%scale_done = icmp sge i32 %%i, %%prec2
  br i1 %%scale_done, label %%round, label %%scale_body
scale_body:
  %%next_factor = fmul double %%factor, 1.000000e+01
  %%next_i = add i32 %%i, 1
  br label %%scale
round:
  %%scaled = fmul double %%magnitude, %%factor
  %%rounded = fadd double %%scaled, 5.000000e-01
  %%total = fptoui double %%rounded to i64
  %%factor_i = fptoui double %%factor to i64
  %%int_part = udiv i64 %%total, %%factor_i
  %%frac_part = urem i64 %%total, %%factor_i
  br label %%trim
trim:
  %%t_prec = phi i32 [%%prec2, %%round], [%%t_prec_next, %%trim_body]
  %%t_frac = phi i64 [%%frac_part, %%round], [%%t_frac_next, %%trim_body]
  %%t_rem = urem i64 %%t_frac, 10
  %%t_zero = icmp eq i64 %%t_rem, 0
  %%t_more = icmp sgt i32 %%t_prec, 0
  %%t_go = and i1 %%prec_default, %%t_zero
  %%t_go2 = and i1 %%t_go, %%t_more
  br i1 %%t_go2, label %%trim_body, label %%print_int
trim_body:
  %%t_frac_next = udiv i64 %%t_frac, 10
  %%t_prec_next = sub i32 %%t_prec, 1
  br label %%trim
print_int:
  %%sign = select i1 %%neg, i32 1, i32 0
  %%s_int = call i32 @__va_fmt_uint_core(i32 %%fd, i64 %%int_part, i32 10, i32 0, i32 0, i32 0, i32 %%sign)
  %%no_frac = icmp eq i32 %%t_prec, 0
  br i1 %%no_frac, label %%done, label %%frac
frac:
  %%dot_buf = alloca i8
  store i8 46, ptr %%dot_buf
  %%s_dot = call i32 @__va_write_fd(i32 %%fd, ptr %%dot_buf, i%d 1)
  %%s_frac = call i32 @__va_fmt_uint_core(i32 %%fd, i64 %%t_frac, i32 10, i32 0, i32 %%t_prec, i32 1, i32 0)
  %%status = or i32 %%s_int, %%s_dot
  %%status2 = or i32 %%status, %%s_frac
  ret i32 %%status2
done:
  ret i32 %%s_int
}
|}
      bits bits bits bits bits bits bits bits bits bits bits bits bits bits bits
      bits bits
  ^ Printf.sprintf
      {|
declare void @llvm.memcpy.p0.p0.i%d(ptr, ptr, i%d, i1)
@__va_fmt_buf_ptr = internal %sglobal ptr null
@__va_fmt_buf_len = internal %sglobal i%d 0
@__va_fmt_buf_pos = internal %sglobal i%d 0
@__va_fmt_buf_alloc = internal %sglobal ptr null
@__va_fmt_buf_fd = internal %sglobal i32 -2

define i32 @__va_fmt_buf_append(ptr %%p, i%d %%n) {
entry:
  %%pos = load i%d, ptr @__va_fmt_buf_pos
  %%len = load i%d, ptr @__va_fmt_buf_len
  %%avail = sub i%d %%len, %%pos
  %%fits = icmp ule i%d %%n, %%avail
  br i1 %%fits, label %%copy, label %%grow_check
grow_check:
  %%alloc = load ptr, ptr @__va_fmt_buf_alloc
  %%has_alloc = icmp ne ptr %%alloc, null
  br i1 %%has_alloc, label %%grow, label %%fd_check
fd_check:
  %%fd = load i32, ptr @__va_fmt_buf_fd
  %%is_fd = icmp sge i32 %%fd, -1
  br i1 %%is_fd, label %%flush, label %%partial
flush:
  %%flush_ptr = load ptr, ptr @__va_fmt_buf_ptr
  %%flush_status = call i32 @__va_write_raw(i32 %%fd, ptr %%flush_ptr, i%d %%pos)
  %%flush_bad = icmp ne i32 %%flush_status, 0
  br i1 %%flush_bad, label %%flush_err, label %%flushed
flush_err:
  ret i32 1
flushed:
  %%big = icmp uge i%d %%n, %%len
  br i1 %%big, label %%direct, label %%reset
direct:
  %%direct_status = call i32 @__va_write_raw(i32 %%fd, ptr %%p, i%d %%n)
  store i%d 0, ptr @__va_fmt_buf_pos
  ret i32 %%direct_status
reset:
  store i%d 0, ptr @__va_fmt_buf_pos
  br label %%copy
grow:
  %%need = add i%d %%pos, %%n
  %%double = mul i%d %%len, 2
  %%cap0 = icmp ugt i%d %%double, %%need
  %%cap = select i1 %%cap0, i%d %%double, i%d %%need
  %%ctx = load ptr, ptr %%alloc
  %%alloc_fn_slot = getelementptr i8, ptr %%alloc, i64 8
  %%alloc_fn = load ptr, ptr %%alloc_fn_slot
  %%alloc_env_slot = getelementptr i8, ptr %%alloc, i64 16
  %%alloc_env = load ptr, ptr %%alloc_env_slot
  %%new_res = call { i32, ptr } %%alloc_fn(ptr %%alloc_env, ptr %%ctx, i%d %%cap, i%d 1)
  %%tag = extractvalue { i32, ptr } %%new_res, 0
  %%failed = icmp ne i32 %%tag, 0
  br i1 %%failed, label %%partial, label %%grown
grown:
  %%new_ptr = extractvalue { i32, ptr } %%new_res, 1
  %%old_ptr = load ptr, ptr @__va_fmt_buf_ptr
  call void @llvm.memcpy.p0.p0.i%d(ptr %%new_ptr, ptr %%old_ptr, i%d %%pos, i1 false)
  %%free_fn_slot = getelementptr i8, ptr %%alloc, i64 40
  %%free_fn = load ptr, ptr %%free_fn_slot
  %%free_env_slot = getelementptr i8, ptr %%alloc, i64 48
  %%free_env = load ptr, ptr %%free_env_slot
  call void %%free_fn(ptr %%free_env, ptr %%ctx, ptr %%old_ptr, i%d %%len, i%d 1)
  store ptr %%new_ptr, ptr @__va_fmt_buf_ptr
  store i%d %%cap, ptr @__va_fmt_buf_len
  br label %%copy
partial:
  %%take = select i1 %%fits, i%d %%n, i%d %%avail
  br label %%copy_partial
copy:
  %%take2 = phi i%d [%%n, %%entry], [%%n, %%grown], [%%n, %%reset]
  br label %%do_copy
copy_partial:
  br label %%do_copy
do_copy:
  %%count = phi i%d [%%take2, %%copy], [%%take, %%copy_partial]
  %%cur_pos = load i%d, ptr @__va_fmt_buf_pos
  %%dst_base = load ptr, ptr @__va_fmt_buf_ptr
  %%dst = getelementptr i8, ptr %%dst_base, i%d %%cur_pos
  call void @llvm.memcpy.p0.p0.i%d(ptr %%dst, ptr %%p, i%d %%count, i1 false)
  %%new_pos = add i%d %%cur_pos, %%count
  store i%d %%new_pos, ptr @__va_fmt_buf_pos
  %%complete = icmp eq i%d %%count, %%n
  %%status = select i1 %%complete, i32 0, i32 1
  ret i32 %%status
}

define i32 @__va_write_fd(i32 %%fd, ptr %%p, i%d %%n) {
entry:
  %%is_buf = icmp eq i32 %%fd, -2
  br i1 %%is_buf, label %%buf, label %%check_out
buf:
  %%status = call i32 @__va_fmt_buf_append(ptr %%p, i%d %%n)
  ret i32 %%status
check_out:
  %%is_out = icmp eq i32 %%fd, 1
  br i1 %%is_out, label %%out, label %%check_err
out:
  %%status3 = call i32 @__va_stdout_write(ptr %%p, i%d %%n)
  ret i32 %%status3
check_err:
  %%is_err = icmp eq i32 %%fd, 2
  br i1 %%is_err, label %%err_flush, label %%raw
err_flush:
  %%flush_status = call i32 @__va_host_stdout_flush()
  br label %%raw
raw:
  %%status2 = call i32 @__va_write_raw(i32 %%fd, ptr %%p, i%d %%n)
  ret i32 %%status2
}

define void @__va_fmt_buf_load(ptr %%state) {
entry:
  %%ptr_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 0
  %%buf_ptr = load ptr, ptr %%ptr_slot
  store ptr %%buf_ptr, ptr @__va_fmt_buf_ptr
  %%len_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 1
  %%buf_len = load i%d, ptr %%len_slot
  store i%d %%buf_len, ptr @__va_fmt_buf_len
  %%pos_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 2
  %%buf_pos = load i%d, ptr %%pos_slot
  store i%d %%buf_pos, ptr @__va_fmt_buf_pos
  %%alloc_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 3
  %%alloc_ptr = load ptr, ptr %%alloc_slot
  store ptr %%alloc_ptr, ptr @__va_fmt_buf_alloc
  %%fd_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 4
  %%fd_val = load i32, ptr %%fd_slot
  store i32 %%fd_val, ptr @__va_fmt_buf_fd
  ret void
}

define void @__va_fmt_buf_store(ptr %%state) {
entry:
  %%ptr_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 0
  %%buf_ptr = load ptr, ptr @__va_fmt_buf_ptr
  store ptr %%buf_ptr, ptr %%ptr_slot
  %%len_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 1
  %%buf_len = load i%d, ptr %%len_slot
  store i%d %%buf_len, ptr %%len_slot
  %%pos_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 2
  %%buf_pos = load i%d, ptr @__va_fmt_buf_pos
  store i%d %%buf_pos, ptr %%pos_slot
  %%fd_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 4
  %%fd_val = load i32, ptr @__va_fmt_buf_fd
  store i32 %%fd_val, ptr %%fd_slot
  ret void
}

define void @__va_fmt_buf_begin(ptr %%state, ptr %%buf, i%d %%len) {
entry:
  %%ptr_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 0
  store ptr %%buf, ptr %%ptr_slot
  %%len_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 1
  store i%d %%len, ptr %%len_slot
  %%pos_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 2
  store i%d 0, ptr %%pos_slot
  %%alloc_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 3
  store ptr null, ptr %%alloc_slot
  %%fd_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 4
  store i32 -2, ptr %%fd_slot
  ret void
}

define i32 @__va_fmt_buf_begin_alloc(ptr %%state, ptr %%alloc) {
entry:
  %%ctx = load ptr, ptr %%alloc
  %%alloc_fn_slot = getelementptr i8, ptr %%alloc, i64 8
  %%alloc_fn = load ptr, ptr %%alloc_fn_slot
  %%alloc_env_slot = getelementptr i8, ptr %%alloc, i64 16
  %%alloc_env = load ptr, ptr %%alloc_env_slot
  %%res = call { i32, ptr } %%alloc_fn(ptr %%alloc_env, ptr %%ctx, i%d 256, i%d 1)
  %%tag = extractvalue { i32, ptr } %%res, 0
  %%failed = icmp ne i32 %%tag, 0
  br i1 %%failed, label %%err, label %%ok
err:
  call void @__va_fmt_buf_begin(ptr %%state, ptr null, i%d 0)
  ret i32 1
ok:
  %%buf = extractvalue { i32, ptr } %%res, 1
  call void @__va_fmt_buf_begin(ptr %%state, ptr %%buf, i%d 256)
  %%alloc_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 3
  store ptr %%alloc, ptr %%alloc_slot
  ret i32 0
}

define i32 @__va_fmt_buf_str(ptr %%state, ptr %%p, i%d %%n) {
entry:
  call void @__va_fmt_buf_load(ptr %%state)
  %%status = call i32 @__va_fmt_str(i32 -2, ptr %%p, i%d %%n)
  call void @__va_fmt_buf_store(ptr %%state)
  ret i32 %%status
}

define i32 @__va_fmt_buf_i64(ptr %%state, i64 %%v, i32 %%base, i32 %%upper, i32 %%width, i32 %%zero) {
entry:
  call void @__va_fmt_buf_load(ptr %%state)
  %%status = call i32 @__va_fmt_i64(i32 -2, i64 %%v, i32 %%base, i32 %%upper, i32 %%width, i32 %%zero)
  call void @__va_fmt_buf_store(ptr %%state)
  ret i32 %%status
}

define i32 @__va_fmt_buf_u64(ptr %%state, i64 %%v, i32 %%base, i32 %%upper, i32 %%width, i32 %%zero) {
entry:
  call void @__va_fmt_buf_load(ptr %%state)
  %%status = call i32 @__va_fmt_u64(i32 -2, i64 %%v, i32 %%base, i32 %%upper, i32 %%width, i32 %%zero)
  call void @__va_fmt_buf_store(ptr %%state)
  ret i32 %%status
}

define i32 @__va_fmt_buf_f64(ptr %%state, double %%v, i32 %%precision) {
entry:
  call void @__va_fmt_buf_load(ptr %%state)
  %%status = call i32 @__va_fmt_f64(i32 -2, double %%v, i32 %%precision)
  call void @__va_fmt_buf_store(ptr %%state)
  ret i32 %%status
}

define i32 @__va_fmt_buf_bool(ptr %%state, i1 %%v) {
entry:
  call void @__va_fmt_buf_load(ptr %%state)
  %%status = call i32 @__va_fmt_bool(i32 -2, i1 %%v)
  call void @__va_fmt_buf_store(ptr %%state)
  ret i32 %%status
}

define i32 @__va_fmt_buf_char(ptr %%state, i32 %%v) {
entry:
  call void @__va_fmt_buf_load(ptr %%state)
  %%status = call i32 @__va_fmt_char(i32 -2, i32 %%v)
  call void @__va_fmt_buf_store(ptr %%state)
  ret i32 %%status
}


define void @__va_fmt_buf_free(ptr %%state) {
entry:
  %%alloc_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 3
  %%alloc = load ptr, ptr %%alloc_slot
  %%has = icmp ne ptr %%alloc, null
  br i1 %%has, label %%go, label %%done
go:
  %%ptr_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 0
  %%buf = load ptr, ptr %%ptr_slot
  %%len_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 1
  %%len = load i%d, ptr %%len_slot
  %%ctx = load ptr, ptr %%alloc
  %%free_fn_slot = getelementptr i8, ptr %%alloc, i64 40
  %%free_fn = load ptr, ptr %%free_fn_slot
  %%free_env_slot = getelementptr i8, ptr %%alloc, i64 48
  %%free_env = load ptr, ptr %%free_env_slot
  call void %%free_fn(ptr %%free_env, ptr %%ctx, ptr %%buf, i%d %%len, i%d 1)
  br label %%done
done:
  ret void
}

define { i32, { ptr, i%d } } @__va_fmt_buf_result(ptr %%state, i32 %%status) {
entry:
  %%ptr_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 0
  %%buf_ptr = load ptr, ptr %%ptr_slot
  %%pos_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 2
  %%buf_pos = load i%d, ptr %%pos_slot
  %%a = insertvalue { i32, { ptr, i%d } } zeroinitializer, i32 %%status, 0
  %%b = insertvalue { i32, { ptr, i%d } } %%a, ptr %%buf_ptr, 1, 0
  %%c = insertvalue { i32, { ptr, i%d } } %%b, i%d %%buf_pos, 1, 1
  ret { i32, { ptr, i%d } } %%c
}

define { ptr, i%d } @__va_fmt_frame_result(ptr %%state, i32 %%status) {
entry:
  %%ptr_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 0
  %%buf_ptr = load ptr, ptr %%ptr_slot
  %%pos_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 2
  %%buf_pos = load i%d, ptr %%pos_slot
  %%a = insertvalue { ptr, i%d } zeroinitializer, ptr %%buf_ptr, 0
  %%b = insertvalue { ptr, i%d } %%a, i%d %%buf_pos, 1
  ret { ptr, i%d } %%b
}
|}
      bits bits
      (if t.arch = Target.X86_64 && t.os = Target.Linux then
         "thread_local(localexec) "
       else "")
      (if t.arch = Target.X86_64 && t.os = Target.Linux then
         "thread_local(localexec) "
       else "")
      bits
      (if t.arch = Target.X86_64 && t.os = Target.Linux then
         "thread_local(localexec) "
       else "")
      bits
      (if t.arch = Target.X86_64 && t.os = Target.Linux then
         "thread_local(localexec) "
       else "")
      (if t.arch = Target.X86_64 && t.os = Target.Linux then
         "thread_local(localexec) "
       else "")
      bits bits bits bits bits bits bits bits bits bits bits bits bits bits bits
      bits bits bits bits bits bits bits bits bits bits bits bits bits bits bits
      bits bits bits bits bits bits bits bits bits bits bits bits bits bits bits
      bits bits bits bits bits bits bits bits bits bits bits bits bits bits bits
      bits bits bits bits bits bits bits bits bits bits bits bits bits bits bits
      bits bits bits bits bits bits bits bits bits bits bits bits bits bits bits
      bits bits bits bits bits bits bits bits bits bits bits bits bits bits bits
      bits bits bits bits bits bits bits bits bits
  ^ Printf.sprintf
      {|
define void @__va_fmt_fd_begin(ptr %%state, ptr %%buf, i%d %%len, i32 %%fd) {
entry:
  call void @__va_fmt_buf_begin(ptr %%state, ptr %%buf, i%d %%len)
  %%fd_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 4
  store i32 %%fd, ptr %%fd_slot
  ret void
}

define { i32, i8 } @__va_fmt_fd_result(ptr %%state, i32 %%status, i32 %%io_tag) {
entry:
  %%ptr_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 0
  %%buf_ptr = load ptr, ptr %%ptr_slot
  %%pos_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 2
  %%buf_pos = load i%d, ptr %%pos_slot
  %%fd_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 4
  %%fd = load i32, ptr %%fd_slot
  %%write_status = call i32 @__va_write_fd(i32 %%fd, ptr %%buf_ptr, i%d %%buf_pos)
  %%combined = or i32 %%status, %%write_status
  %%bad = icmp ne i32 %%combined, 0
  %%tag = select i1 %%bad, i32 %%io_tag, i32 0
  %%a = insertvalue { i32, i8 } zeroinitializer, i32 %%tag, 0
  ret { i32, i8 } %%a
}
|}
      bits bits bits bits bits bits bits bits bits bits bits bits

let emit t ~syscall = fix_same_width_casts (emit_raw t ~syscall)
