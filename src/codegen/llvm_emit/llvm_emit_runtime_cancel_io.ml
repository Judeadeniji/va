open Llvm_emit_runtime_cancel_sys

let linux_io_ir (n : numbers) =
  Printf.sprintf
    {|
define i64 @__va_bd_read_once(i64 %%fd, ptr %%buf, i64 %%len) {
entry:
  %%buf_i = ptrtoint ptr %%buf to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%fd, i64 %%buf_i, i64 %%len, i64 0, i64 0, i64 0)
  ret i64 %%r
}

define i64 @__va_bd_write_once(i64 %%fd, ptr %%buf, i64 %%len) {
entry:
  %%buf_i = ptrtoint ptr %%buf to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%fd, i64 %%buf_i, i64 %%len, i64 0, i64 0, i64 0)
  ret i64 %%r
}

define i64 @__va_host_read_bd(ptr %%node, i64 %%fd, ptr %%buf, i64 %%len) {
entry:
  %%res = alloca i64
  store i64 0, ptr %%res
  call void @__va_bd_register(ptr %%node)
  %%code0 = call i64 @__va_bd_kind_code(ptr %%node)
  %%done0 = icmp ne i64 %%code0, 0
  br i1 %%done0, label %%out_code0, label %%check_len
out_code0:
  store i64 %%code0, ptr %%res
  br label %%exit
check_len:
  %%empty = icmp sle i64 %%len, 0
  br i1 %%empty, label %%exit, label %%classify
classify:
  %%regular = call i1 @__va_bd_is_regular(i64 %%fd)
  br i1 %%regular, label %%regular_read, label %%poll_loop
regular_read:
  %%chunk = select i1 %%regular, i64 %%len, i64 %%len
  %%big = icmp sgt i64 %%len, 1048576
  %%take = select i1 %%big, i64 1048576, i64 %%len
  %%r = call i64 @__va_bd_read_once(i64 %%fd, ptr %%buf, i64 %%take)
  %%intr = icmp eq i64 %%r, -4
  br i1 %%intr, label %%regular_intr, label %%regular_done
regular_intr:
  %%code1 = call i64 @__va_bd_kind_code(ptr %%node)
  %%done1 = icmp ne i64 %%code1, 0
  br i1 %%done1, label %%out_code1, label %%regular_read
out_code1:
  store i64 %%code1, ptr %%res
  br label %%exit
regular_done:
  store i64 %%r, ptr %%res
  br label %%exit
poll_loop:
  %%code2 = call i64 @__va_bd_kind_code(ptr %%node)
  %%done2 = icmp ne i64 %%code2, 0
  br i1 %%done2, label %%out_code2, label %%wait
out_code2:
  store i64 %%code2, ptr %%res
  br label %%exit
wait:
  %%w = call i64 @__va_bd_wait(ptr %%node, i64 %%fd, i64 1, i64 0)
  %%w_ready = icmp eq i64 %%w, 0
  br i1 %%w_ready, label %%do_read, label %%wait_code
wait_code:
  %%w_cancel = icmp eq i64 %%w, 1
  %%w_deadline = icmp eq i64 %%w, 2
  %%wc = select i1 %%w_cancel, i64 -10001, i64 %%w
  %%wd = select i1 %%w_deadline, i64 -10002, i64 %%wc
  store i64 %%wd, ptr %%res
  br label %%exit
do_read:
  %%rbig = icmp sgt i64 %%len, 65536
  %%rtake = select i1 %%rbig, i64 65536, i64 %%len
  %%rr = call i64 @__va_bd_read_once(i64 %%fd, ptr %%buf, i64 %%rtake)
  %%r_intr = icmp eq i64 %%rr, -4
  %%r_again = icmp eq i64 %%rr, -11
  %%retry = or i1 %%r_intr, %%r_again
  br i1 %%retry, label %%poll_loop, label %%read_done
read_done:
  store i64 %%rr, ptr %%res
  br label %%exit
exit:
  call void @__va_bd_unregister(ptr %%node)
  %%result = load i64, ptr %%res
  ret i64 %%result
}

define i64 @__va_bd_write_raw_bd(ptr %%node, i64 %%fd, ptr %%buf, i64 %%len) {
entry:
  %%res = alloca i64
  store i64 0, ptr %%res
  %%code0 = call i64 @__va_bd_kind_code(ptr %%node)
  %%done0 = icmp ne i64 %%code0, 0
  br i1 %%done0, label %%out_code0, label %%check_len
out_code0:
  store i64 %%code0, ptr %%res
  br label %%exit
check_len:
  %%empty = icmp sle i64 %%len, 0
  br i1 %%empty, label %%exit, label %%classify
classify:
  %%regular = call i1 @__va_bd_is_regular(i64 %%fd)
  br i1 %%regular, label %%regular_write, label %%poll_loop
regular_write:
  %%big = icmp sgt i64 %%len, 1048576
  %%take = select i1 %%big, i64 1048576, i64 %%len
  %%r = call i64 @__va_bd_write_once(i64 %%fd, ptr %%buf, i64 %%take)
  %%intr = icmp eq i64 %%r, -4
  br i1 %%intr, label %%regular_intr, label %%regular_done
regular_intr:
  %%code1 = call i64 @__va_bd_kind_code(ptr %%node)
  %%done1 = icmp ne i64 %%code1, 0
  br i1 %%done1, label %%out_code1, label %%regular_write
out_code1:
  store i64 %%code1, ptr %%res
  br label %%exit
regular_done:
  store i64 %%r, ptr %%res
  br label %%exit
poll_loop:
  %%code2 = call i64 @__va_bd_kind_code(ptr %%node)
  %%done2 = icmp ne i64 %%code2, 0
  br i1 %%done2, label %%out_code2, label %%wait
out_code2:
  store i64 %%code2, ptr %%res
  br label %%exit
wait:
  %%w = call i64 @__va_bd_wait(ptr %%node, i64 %%fd, i64 4, i64 0)
  %%w_ready = icmp eq i64 %%w, 0
  br i1 %%w_ready, label %%do_write, label %%wait_code
wait_code:
  %%w_cancel = icmp eq i64 %%w, 1
  %%w_deadline = icmp eq i64 %%w, 2
  %%wc = select i1 %%w_cancel, i64 -10001, i64 %%w
  %%wd = select i1 %%w_deadline, i64 -10002, i64 %%wc
  store i64 %%wd, ptr %%res
  br label %%exit
do_write:
  %%wbig = icmp sgt i64 %%len, 4096
  %%wtake = select i1 %%wbig, i64 4096, i64 %%len
  %%wr = call i64 @__va_bd_write_once(i64 %%fd, ptr %%buf, i64 %%wtake)
  %%w_intr = icmp eq i64 %%wr, -4
  %%w_again = icmp eq i64 %%wr, -11
  %%retry = or i1 %%w_intr, %%w_again
  br i1 %%retry, label %%poll_loop, label %%write_done
write_done:
  store i64 %%wr, ptr %%res
  br label %%exit
exit:
  %%result = load i64, ptr %%res
  ret i64 %%result
}
|}
    n.read n.write

(* Stdout-buffer aware write/flush. The buffer globals and lock are
   emitted by the fmt runtime in the same module. Bits is the target
   pointer width; the buffer length global has that width. *)
let linux_stdout_ir bits =
  Printf.sprintf
    {|
define i64 @__va_stdout_flush_bd_locked(ptr %%node) {
entry:
  %%res = alloca i64
  store i64 0, ptr %%res
  br label %%loop
loop:
  %%len_w = load i%d, ptr @__va_stdout_len
  %%len = sext i%d %%len_w to i64
  %%empty = icmp eq i64 %%len, 0
  br i1 %%empty, label %%exit, label %%write
write:
  %%r = call i64 @__va_bd_write_raw_bd(ptr %%node, i64 1, ptr @__va_stdout_buf, i64 %%len)
  %%failed = icmp sle i64 %%r, 0
  br i1 %%failed, label %%fail, label %%advance
fail:
  %%zero = icmp eq i64 %%r, 0
  %%code = select i1 %%zero, i64 -5, i64 %%r
  store i64 %%code, ptr %%res
  br label %%exit
advance:
  %%remaining = sub i64 %%len, %%r
  %%src = getelementptr i8, ptr @__va_stdout_buf, i64 %%r
  call void @llvm.memmove.p0.p0.i64(ptr @__va_stdout_buf, ptr %%src, i64 %%remaining, i1 false)
  %%remaining_w = trunc i64 %%remaining to i%d
  store i%d %%remaining_w, ptr @__va_stdout_len
  br label %%loop
exit:
  %%result = load i64, ptr %%res
  ret i64 %%result
}

define i64 @__va_host_flush_bd(ptr %%node, i64 %%fd) {
entry:
  %%res = alloca i64
  store i64 0, ptr %%res
  call void @__va_bd_register(ptr %%node)
  %%code0 = call i64 @__va_bd_kind_code(ptr %%node)
  %%done0 = icmp ne i64 %%code0, 0
  br i1 %%done0, label %%out_code0, label %%check_fd
out_code0:
  store i64 %%code0, ptr %%res
  br label %%exit
check_fd:
  %%is_out = icmp eq i64 %%fd, 1
  br i1 %%is_out, label %%flush_out, label %%exit
flush_out:
  call void @__va_stdout_lock()
  %%r = call i64 @__va_stdout_flush_bd_locked(ptr %%node)
  call void @__va_stdout_unlock()
  store i64 %%r, ptr %%res
  br label %%exit
exit:
  call void @__va_bd_unregister(ptr %%node)
  %%result = load i64, ptr %%res
  ret i64 %%result
}

define i64 @__va_host_write_bd(ptr %%node, i64 %%fd, ptr %%buf, i64 %%len) {
entry:
  %%res = alloca i64
  store i64 0, ptr %%res
  call void @__va_bd_register(ptr %%node)
  %%is_out = icmp eq i64 %%fd, 1
  br i1 %%is_out, label %%out_path, label %%raw_path
raw_path:
  %%rr = call i64 @__va_bd_write_raw_bd(ptr %%node, i64 %%fd, ptr %%buf, i64 %%len)
  store i64 %%rr, ptr %%res
  br label %%exit
out_path:
  %%code0 = call i64 @__va_bd_kind_code(ptr %%node)
  %%done0 = icmp ne i64 %%code0, 0
  br i1 %%done0, label %%out_code0, label %%lock
out_code0:
  store i64 %%code0, ptr %%res
  br label %%exit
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
  %%cur_w = load i%d, ptr @__va_stdout_len
  %%cur = sext i%d %%cur_w to i64
  %%big = icmp sge i64 %%len, 8192
  %%total = add i64 %%cur, %%len
  %%overflow = icmp sgt i64 %%total, 8192
  %%need_flush = or i1 %%big, %%overflow
  br i1 %%need_flush, label %%flush_first, label %%append
flush_first:
  %%fr = call i64 @__va_stdout_flush_bd_locked(ptr %%node)
  %%flush_failed = icmp ne i64 %%fr, 0
  br i1 %%flush_failed, label %%flush_fail, label %%after_flush
flush_fail:
  call void @__va_stdout_unlock()
  store i64 %%fr, ptr %%res
  br label %%exit
after_flush:
  br i1 %%big, label %%big_write, label %%append
big_write:
  call void @__va_stdout_unlock()
  %%br = call i64 @__va_bd_write_raw_bd(ptr %%node, i64 1, ptr %%buf, i64 %%len)
  store i64 %%br, ptr %%res
  br label %%exit
append:
  %%cur2_w = load i%d, ptr @__va_stdout_len
  %%cur2 = sext i%d %%cur2_w to i64
  %%dst = getelementptr i8, ptr @__va_stdout_buf, i64 %%cur2
  call void @llvm.memcpy.p0.p0.i64(ptr %%dst, ptr %%buf, i64 %%len, i1 false)
  %%new_len = add i64 %%cur2, %%len
  %%new_len_w = trunc i64 %%new_len to i%d
  store i%d %%new_len_w, ptr @__va_stdout_len
  %%tty = icmp eq i32 %%mode, 1
  br i1 %%tty, label %%scan, label %%append_done
scan:
  br label %%scan_loop
scan_loop:
  %%i = phi i64 [0, %%scan], [%%next_i, %%scan_next]
  %%scan_done = icmp uge i64 %%i, %%len
  br i1 %%scan_done, label %%append_done, label %%scan_body
scan_body:
  %%slot = getelementptr i8, ptr %%buf, i64 %%i
  %%c = load i8, ptr %%slot
  %%is_nl = icmp eq i8 %%c, 10
  br i1 %%is_nl, label %%line_flush, label %%scan_next
scan_next:
  %%next_i = add i64 %%i, 1
  br label %%scan_loop
line_flush:
  %%lr = call i64 @__va_stdout_flush_bd_locked(ptr %%node)
  br label %%append_done
append_done:
  call void @__va_stdout_unlock()
  store i64 %%len, ptr %%res
  br label %%exit
exit:
  call void @__va_bd_unregister(ptr %%node)
  %%result = load i64, ptr %%res
  ret i64 %%result
}
|}
    bits bits bits bits bits bits bits bits bits bits

let linux_wait_ir (n : numbers) =
  Printf.sprintf
    {|
define i64 @__va_host_sleep_bd(ptr %%node, i64 %%ns) {
entry:
  %%res = alloca i64
  store i64 0, ptr %%res
  call void @__va_bd_register(ptr %%node)
  %%code0 = call i64 @__va_bd_kind_code(ptr %%node)
  %%done0 = icmp ne i64 %%code0, 0
  br i1 %%done0, label %%out_code0, label %%check_ns
out_code0:
  store i64 %%code0, ptr %%res
  br label %%exit
check_ns:
  %%empty = icmp sle i64 %%ns, 0
  br i1 %%empty, label %%exit, label %%compute_end
compute_end:
  %%now = call i64 @__va_now_ns()
  %%end0 = add i64 %%now, %%ns
  %%overflow = icmp slt i64 %%end0, %%now
  %%end = select i1 %%overflow, i64 9223372036854775807, i64 %%end0
  br label %%loop
loop:
  %%code = call i64 @__va_bd_kind_code(ptr %%node)
  %%done = icmp ne i64 %%code, 0
  br i1 %%done, label %%out_code, label %%wait
out_code:
  store i64 %%code, ptr %%res
  br label %%exit
wait:
  %%now2 = call i64 @__va_now_ns()
  %%left = sub i64 %%end, %%now2
  %%finished = icmp sle i64 %%left, 0
  br i1 %%finished, label %%exit, label %%do_wait
do_wait:
  %%w = call i64 @__va_bd_wait(ptr %%node, i64 -1, i64 0, i64 %%end)
  %%w_timeout = icmp eq i64 %%w, 3
  br i1 %%w_timeout, label %%exit, label %%wait_code
wait_code:
  %%w_cancel = icmp eq i64 %%w, 1
  %%w_deadline = icmp eq i64 %%w, 2
  %%wc = select i1 %%w_cancel, i64 -10001, i64 %%w
  %%wd = select i1 %%w_deadline, i64 -10002, i64 %%wc
  %%w_err = icmp slt i64 %%wd, 0
  br i1 %%w_err, label %%out_w, label %%loop
out_w:
  store i64 %%wd, ptr %%res
  br label %%exit
exit:
  call void @__va_bd_unregister(ptr %%node)
  %%result = load i64, ptr %%res
  ret i64 %%result
}

define i64 @__va_bd_decode_wait(i32 %%raw) {
entry:
  %%exited = and i32 %%raw, 127
  %%is_exit = icmp eq i32 %%exited, 0
  %%code = lshr i32 %%raw, 8
  %%code64 = sext i32 %%code to i64
  %%signal = and i32 %%raw, 127
  %%signal64 = sext i32 %%signal to i64
  %%neg_signal = sub i64 0, %%signal64
  %%result = select i1 %%is_exit, i64 %%code64, i64 %%neg_signal
  ret i64 %%result
}

define i64 @__va_host_wait_bd(ptr %%node, i64 %%pid) {
entry:
  %%res = alloca i64
  %%status = alloca i32
  store i64 0, ptr %%res
  call void @__va_bd_register(ptr %%node)
  %%pidfd = call i64 @__va_host_sys6(i64 %d, i64 %%pid, i64 0, i64 0, i64 0, i64 0, i64 0)
  %%have_pidfd = icmp sge i64 %%pidfd, 0
  br label %%loop
loop:
  %%code = call i64 @__va_bd_kind_code(ptr %%node)
  %%done = icmp ne i64 %%code, 0
  br i1 %%done, label %%out_code, label %%try_wait
out_code:
  store i64 %%code, ptr %%res
  br label %%exit
try_wait:
  %%status_i = ptrtoint ptr %%status to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%pid, i64 %%status_i, i64 1, i64 0, i64 0, i64 0)
  %%reaped = icmp sgt i64 %%r, 0
  br i1 %%reaped, label %%decode, label %%check_r
decode:
  %%raw = load i32, ptr %%status
  %%decoded = call i64 @__va_bd_decode_wait(i32 %%raw)
  store i64 %%decoded, ptr %%res
  br label %%exit
check_r:
  %%failed = icmp slt i64 %%r, 0
  %%intr = icmp eq i64 %%r, -4
  br i1 %%intr, label %%loop, label %%check_fail
check_fail:
  br i1 %%failed, label %%out_r, label %%wait
out_r:
  store i64 %%r, ptr %%res
  br label %%exit
wait:
  %%now = call i64 @__va_now_ns()
  %%slice_end = add i64 %%now, 1000000
  %%wait_fd = select i1 %%have_pidfd, i64 %%pidfd, i64 -1
  %%extra = select i1 %%have_pidfd, i64 0, i64 %%slice_end
  %%w = call i64 @__va_bd_wait(ptr %%node, i64 %%wait_fd, i64 1, i64 %%extra)
  %%w_ready = icmp eq i64 %%w, 0
  %%w_timeout = icmp eq i64 %%w, 3
  %%again = or i1 %%w_ready, %%w_timeout
  br i1 %%again, label %%loop, label %%wait_code
wait_code:
  %%w_cancel = icmp eq i64 %%w, 1
  %%w_deadline = icmp eq i64 %%w, 2
  %%wc = select i1 %%w_cancel, i64 -10001, i64 %%w
  %%wd = select i1 %%w_deadline, i64 -10002, i64 %%wc
  store i64 %%wd, ptr %%res
  br label %%exit
exit:
  br i1 %%have_pidfd, label %%close_pidfd, label %%finish
close_pidfd:
  %%cr = call i64 @__va_host_sys6(i64 %d, i64 %%pidfd, i64 0, i64 0, i64 0, i64 0, i64 0)
  br label %%finish
finish:
  call void @__va_bd_unregister(ptr %%node)
  %%result = load i64, ptr %%res
  ret i64 %%result
}
|}
    n.pidfd_open n.wait4 n.close
