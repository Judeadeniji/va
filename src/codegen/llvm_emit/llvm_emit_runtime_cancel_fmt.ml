(* Non-Linux hosted fallback: precheck, then the existing blocking
   helper. Cancellation does not wake the block on these targets;
   they are check-only and unverified until run there. *)
let fallback_ir =
  {|
define i64 @__va_backdrop_ensure_wake(ptr %node) {
entry:
  ret i64 -1
}
define void @__va_backdrop_wake(ptr %node) {
entry:
  ret void
}
define void @__va_backdrop_release_wake(ptr %node) {
entry:
  ret void
}
define i64 @__va_bd_kind_code(ptr %node) {
entry:
  %kind = call i32 @__va_backdrop_done_kind(ptr %node)
  %is_cancel = icmp eq i32 %kind, 1
  %is_deadline = icmp eq i32 %kind, 2
  %a = select i1 %is_cancel, i64 -10001, i64 0
  %b = select i1 %is_deadline, i64 -10002, i64 %a
  ret i64 %b
}
define i64 @__va_host_read_bd(ptr %node, i64 %fd, ptr %buf, i64 %len) {
entry:
  %code = call i64 @__va_bd_kind_code(ptr %node)
  %done = icmp ne i64 %code, 0
  br i1 %done, label %out, label %go
out:
  ret i64 %code
go:
  %r = call i64 @__va_host_read(i64 %fd, ptr %buf, i64 %len)
  ret i64 %r
}
define i64 @__va_host_write_bd(ptr %node, i64 %fd, ptr %buf, i64 %len) {
entry:
  %code = call i64 @__va_bd_kind_code(ptr %node)
  %done = icmp ne i64 %code, 0
  br i1 %done, label %out, label %go
out:
  ret i64 %code
go:
  %r = call i64 @__va_host_write(i64 %fd, ptr %buf, i64 %len)
  ret i64 %r
}
define i64 @__va_host_flush_bd(ptr %node, i64 %fd) {
entry:
  %code = call i64 @__va_bd_kind_code(ptr %node)
  %done = icmp ne i64 %code, 0
  br i1 %done, label %out, label %check_fd
out:
  ret i64 %code
check_fd:
  %is_out = icmp eq i64 %fd, 1
  br i1 %is_out, label %flush, label %ok
flush:
  %status = call i32 @__va_host_stdout_flush()
  %failed = icmp ne i32 %status, 0
  %r = select i1 %failed, i64 -5, i64 0
  ret i64 %r
ok:
  ret i64 0
}
define i64 @__va_host_sleep_bd(ptr %node, i64 %ns) {
entry:
  br label %loop
loop:
  %left = phi i64 [%ns, %entry], [%next_left, %slept]
  %code = call i64 @__va_bd_kind_code(ptr %node)
  %done = icmp ne i64 %code, 0
  br i1 %done, label %out, label %check_left
out:
  ret i64 %code
check_left:
  %finished = icmp sle i64 %left, 0
  br i1 %finished, label %ok, label %sleep
ok:
  ret i64 0
sleep:
  %chunk = select i1 %finished, i64 0, i64 %left
  %big = icmp sgt i64 %left, 1000000
  %take = select i1 %big, i64 1000000, i64 %left
  %r = call i64 @__va_host_sleep_ns(i64 %take)
  %failed = icmp slt i64 %r, 0
  br i1 %failed, label %err, label %slept
err:
  ret i64 %r
slept:
  %next_left = sub i64 %left, %take
  br label %loop
}
define i64 @__va_host_wait_bd(ptr %node, i64 %pid) {
entry:
  %code = call i64 @__va_bd_kind_code(ptr %node)
  %done = icmp ne i64 %code, 0
  br i1 %done, label %out, label %go
out:
  ret i64 %code
go:
  %r = call i64 @__va_host_wait(i64 %pid)
  ret i64 %r
}
|}

(* Freestanding: backdrop nodes work for cooperative checks and
   in-memory prechecks; hosted helpers return ENOSYS. The thread
   runtime that normally defines the node functions is omitted in
   freestanding builds, so they are defined here. *)
let freestanding_ir =
  {|
define ptr @__va_backdrop_new(ptr %parent, i64 %deadline) {
entry:
  %node = call ptr @__va_alloc_untracked(i64 4096)
  %isnull = icmp eq ptr %node, null
  br i1 %isnull, label %done, label %init
init:
  store i64 0, ptr %node
  %pp = getelementptr i8, ptr %node, i64 8
  store ptr %parent, ptr %pp
  %dp = getelementptr i8, ptr %node, i64 16
  store i64 %deadline, ptr %dp
  %wp = getelementptr i8, ptr %node, i64 24
  store i64 -1, ptr %wp
  %lp = getelementptr i8, ptr %node, i64 32
  store i32 0, ptr %lp
  %cp = getelementptr i8, ptr %node, i64 40
  store i64 0, ptr %cp
  %rp = getelementptr i8, ptr %node, i64 48
  store i64 0, ptr %rp
  br label %done
done:
  %result = phi ptr [null, %entry], [%node, %init]
  ret ptr %result
}
define void @__va_backdrop_cancel(ptr %node) {
entry:
  %isnull = icmp eq ptr %node, null
  br i1 %isnull, label %done, label %set
set:
  %pair = cmpxchg ptr %node, i64 0, i64 1 acq_rel monotonic, align 8
  br label %done
done:
  ret void
}
define void @__va_backdrop_close(ptr %node) {
entry:
  %isnull = icmp eq ptr %node, null
  br i1 %isnull, label %done, label %set
set:
  %old = atomicrmw xchg ptr %node, i64 2 acq_rel, align 8
  br label %done
done:
  ret void
}
define i64 @__va_now_ns() {
entry:
  ret i64 0
}
define i32 @__va_backdrop_done_kind(ptr %node) {
entry:
  br label %cancel_loop
cancel_loop:
  %cur = phi ptr [%node, %entry], [%parent, %cancel_next]
  %isnull = icmp eq ptr %cur, null
  br i1 %isnull, label %deadline_loop, label %cancel_check
cancel_check:
  %state = load atomic i64, ptr %cur acquire, align 8
  %cancelled = icmp ne i64 %state, 0
  br i1 %cancelled, label %canceled, label %cancel_next
cancel_next:
  %pp = getelementptr i8, ptr %cur, i64 8
  %parent = load ptr, ptr %pp
  br label %cancel_loop
deadline_loop:
  %dcur = phi ptr [%node, %cancel_loop], [%dparent, %deadline_next]
  %dnull = icmp eq ptr %dcur, null
  br i1 %dnull, label %none, label %deadline_check
deadline_check:
  %dp = getelementptr i8, ptr %dcur, i64 16
  %dl = load i64, ptr %dp
  %hasdl = icmp ne i64 %dl, 0
  br i1 %hasdl, label %expired, label %deadline_next
deadline_next:
  %dpp = getelementptr i8, ptr %dcur, i64 8
  %dparent = load ptr, ptr %dpp
  br label %deadline_loop
none:
  ret i32 0
canceled:
  ret i32 1
expired:
  ret i32 2
}
define i1 @__va_backdrop_is_done(ptr %node) {
entry:
  %kind = call i32 @__va_backdrop_done_kind(ptr %node)
  %done = icmp ne i32 %kind, 0
  ret i1 %done
}
define i64 @__va_backdrop_ensure_wake(ptr %node) {
entry:
  ret i64 -1
}
define void @__va_backdrop_wake(ptr %node) {
entry:
  ret void
}
define void @__va_backdrop_release_wake(ptr %node) {
entry:
  ret void
}
define i64 @__va_bd_kind_code(ptr %node) {
entry:
  %kind = call i32 @__va_backdrop_done_kind(ptr %node)
  %is_cancel = icmp eq i32 %kind, 1
  %is_deadline = icmp eq i32 %kind, 2
  %a = select i1 %is_cancel, i64 -10001, i64 0
  %b = select i1 %is_deadline, i64 -10002, i64 %a
  ret i64 %b
}
define i64 @__va_host_read_bd(ptr %node, i64 %fd, ptr %buf, i64 %len) {
entry:
  ret i64 -38
}
define i64 @__va_host_write_bd(ptr %node, i64 %fd, ptr %buf, i64 %len) {
entry:
  ret i64 -38
}
define i64 @__va_host_flush_bd(ptr %node, i64 %fd) {
entry:
  ret i64 -38
}
define i64 @__va_host_sleep_bd(ptr %node, i64 %ns) {
entry:
  %code = call i64 @__va_bd_kind_code(ptr %node)
  ret i64 %code
}
define i64 @__va_host_wait_bd(ptr %node, i64 %pid) {
entry:
  ret i64 -38
}
|}

(* fmt.write result: loop the writer vtable until the formatted
   bytes are out, preserving the writer's error tag (IoError or
   BackdropError) instead of collapsing it. Tags are computed by
   codegen from the declaration order and passed in. *)
let fmt_ir bits =
  Printf.sprintf
    {|
define { i32, i8 } @__va_fmt_writer_result(ptr %%state, ptr %%writer, i32 %%status, ptr %%bd_node, i32 %%io_tag, i32 %%cancel_tag, i32 %%deadline_tag) {
entry:
  %%bad_status = icmp ne i32 %%status, 0
  br i1 %%bad_status, label %%io_err, label %%check_bd
io_err:
  %%a = insertvalue { i32, i8 } zeroinitializer, i32 %%io_tag, 0
  ret { i32, i8 } %%a
check_bd:
  %%kind = call i32 @__va_backdrop_done_kind(ptr %%bd_node)
  %%is_cancel = icmp eq i32 %%kind, 1
  %%is_deadline = icmp eq i32 %%kind, 2
  br i1 %%is_cancel, label %%cancel_err, label %%check_deadline
cancel_err:
  %%b = insertvalue { i32, i8 } zeroinitializer, i32 %%cancel_tag, 0
  ret { i32, i8 } %%b
check_deadline:
  br i1 %%is_deadline, label %%deadline_err, label %%setup
deadline_err:
  %%c = insertvalue { i32, i8 } zeroinitializer, i32 %%deadline_tag, 0
  ret { i32, i8 } %%c
setup:
  %%buf_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 0
  %%buf_ptr = load ptr, ptr %%buf_slot
  %%pos_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 2
  %%buf_pos = load i%d, ptr %%pos_slot
  %%ctx = load ptr, ptr %%writer
  %%fn_slot = getelementptr i8, ptr %%writer, i64 %d
  %%write_fn = load ptr, ptr %%fn_slot
  %%env_slot = getelementptr i8, ptr %%writer, i64 %d
  %%write_env = load ptr, ptr %%env_slot
  %%bd0 = insertvalue { ptr, ptr } zeroinitializer, ptr %%bd_node, 0
  br label %%loop
loop:
  %%off = phi i%d [0, %%setup], [%%next_off, %%next]
  %%remaining = sub i%d %%buf_pos, %%off
  %%finished = icmp eq i%d %%remaining, 0
  br i1 %%finished, label %%ok, label %%call_write
ok:
  ret { i32, i8 } zeroinitializer
call_write:
  %%cur = getelementptr i8, ptr %%buf_ptr, i%d %%off
  %%slice0 = insertvalue { ptr, i%d } zeroinitializer, ptr %%cur, 0
  %%slice = insertvalue { ptr, i%d } %%slice0, i%d %%remaining, 1
  %%written = call { i32, i%d } %%write_fn(ptr %%write_env, { ptr, ptr } %%bd0, ptr %%ctx, { ptr, i%d } %%slice)
  %%tag = extractvalue { i32, i%d } %%written, 0
  %%failed = icmp ne i32 %%tag, 0
  br i1 %%failed, label %%write_err, label %%advance
write_err:
  %%d = insertvalue { i32, i8 } zeroinitializer, i32 %%tag, 0
  ret { i32, i8 } %%d
advance:
  %%n = extractvalue { i32, i%d } %%written, 1
  %%zero_n = icmp eq i%d %%n, 0
  br i1 %%zero_n, label %%io_err, label %%next
next:
  %%next_off = add i%d %%off, %%n
  br label %%loop
}

define { i32, i8 } @__va_fmt_fd_result_bd(ptr %%state, i32 %%status, ptr %%bd_node, i32 %%io_tag, i32 %%cancel_tag, i32 %%deadline_tag) {
entry:
  %%bad_status = icmp ne i32 %%status, 0
  br i1 %%bad_status, label %%io_err, label %%check_bd
io_err:
  %%a = insertvalue { i32, i8 } zeroinitializer, i32 %%io_tag, 0
  ret { i32, i8 } %%a
check_bd:
  %%kind = call i32 @__va_backdrop_done_kind(ptr %%bd_node)
  %%is_cancel = icmp eq i32 %%kind, 1
  %%is_deadline = icmp eq i32 %%kind, 2
  br i1 %%is_cancel, label %%cancel_err, label %%check_deadline
cancel_err:
  %%b = insertvalue { i32, i8 } zeroinitializer, i32 %%cancel_tag, 0
  ret { i32, i8 } %%b
check_deadline:
  br i1 %%is_deadline, label %%deadline_err, label %%setup
deadline_err:
  %%c = insertvalue { i32, i8 } zeroinitializer, i32 %%deadline_tag, 0
  ret { i32, i8 } %%c
setup:
  %%buf_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 0
  %%buf_ptr = load ptr, ptr %%buf_slot
  %%pos_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 2
  %%buf_pos_w = load i%d, ptr %%pos_slot
  %%buf_pos = sext i%d %%buf_pos_w to i64
  %%fd_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 4
  %%fd32 = load i32, ptr %%fd_slot
  %%is_sink = icmp slt i32 %%fd32, 0
  br i1 %%is_sink, label %%ok, label %%loop
ok:
  ret { i32, i8 } zeroinitializer
loop:
  %%off = phi i64 [0, %%setup], [%%next_off, %%advance]
  %%remaining = sub i64 %%buf_pos, %%off
  %%finished = icmp eq i64 %%remaining, 0
  br i1 %%finished, label %%ok, label %%call_write
call_write:
  %%cur = getelementptr i8, ptr %%buf_ptr, i64 %%off
  %%fd = sext i32 %%fd32 to i64
  %%r = call i64 @__va_host_write_bd(ptr %%bd_node, i64 %%fd, ptr %%cur, i64 %%remaining)
  %%progress = icmp sgt i64 %%r, 0
  br i1 %%progress, label %%advance, label %%write_code
advance:
  %%next_off = add i64 %%off, %%r
  br label %%loop
write_code:
  %%r_cancel = icmp eq i64 %%r, -10001
  %%r_deadline = icmp eq i64 %%r, -10002
  br i1 %%r_cancel, label %%cancel_err, label %%check_r_deadline
check_r_deadline:
  br i1 %%r_deadline, label %%deadline_err, label %%io_err
}
|}
    bits bits bits bits bits (bits / 8) (bits / 4) bits bits bits bits bits bits
    bits bits bits bits bits bits bits bits bits bits bits bits bits bits bits
