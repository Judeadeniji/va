open Llvm_emit_runtime_cancel_sys

(* Wake descriptor discipline: the fd slot is only stored under the
   node lock (ensure/release) with atomic release stores, and wake
   holds the lock across load and write. Without that, a concurrent
   final close plus watcher drain could close the descriptor and
   the OS could reuse its number before wake wrote, delivering the
   wake byte to an unrelated file. The eventfd is nonblocking, so
   holding the spin lock across the write cannot block. *)
let linux_ir (n : numbers) =
  Printf.sprintf
    {|
define void @__va_bd_lock(ptr %%node) {
entry:
  %%slot = getelementptr i8, ptr %%node, i64 32
  br label %%try
try:
  %%old = atomicrmw xchg ptr %%slot, i32 1 acquire, align 4
  %%got = icmp eq i32 %%old, 0
  br i1 %%got, label %%done, label %%spin
spin:
  call void @__va_spin_hint()
  br label %%try
done:
  ret void
}

define void @__va_bd_unlock(ptr %%node) {
entry:
  %%slot = getelementptr i8, ptr %%node, i64 32
  store atomic i32 0, ptr %%slot release, align 4
  ret void
}

define i64 @__va_backdrop_ensure_wake(ptr %%node) {
entry:
  %%isnull = icmp eq ptr %%node, null
  br i1 %%isnull, label %%none, label %%lock
none:
  ret i64 -1
lock:
  call void @__va_bd_lock(ptr %%node)
  %%slot = getelementptr i8, ptr %%node, i64 24
  %%cur = load atomic i64, ptr %%slot acquire, align 8
  %%have = icmp sge i64 %%cur, 0
  br i1 %%have, label %%unlock_have, label %%create
create:
  %%fd = call i64 @__va_host_sys6(i64 %d, i64 0, i64 526336, i64 0, i64 0, i64 0, i64 0)
  %%ok = icmp sge i64 %%fd, 0
  br i1 %%ok, label %%store, label %%unlock_fail
store:
  store atomic i64 %%fd, ptr %%slot release, align 8
  call void @__va_bd_unlock(ptr %%node)
  ret i64 %%fd
unlock_have:
  call void @__va_bd_unlock(ptr %%node)
  ret i64 %%cur
unlock_fail:
  call void @__va_bd_unlock(ptr %%node)
  ret i64 -1
}

define void @__va_backdrop_wake(ptr %%node) {
entry:
  %%isnull = icmp eq ptr %%node, null
  br i1 %%isnull, label %%done, label %%go
go:
  call void @__va_bd_lock(ptr %%node)
  %%slot = getelementptr i8, ptr %%node, i64 24
  %%fd = load atomic i64, ptr %%slot acquire, align 8
  %%have = icmp sge i64 %%fd, 0
  br i1 %%have, label %%write, label %%unlock
write:
  %%val = alloca i64
  store i64 1, ptr %%val
  %%val_i = ptrtoint ptr %%val to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%fd, i64 %%val_i, i64 8, i64 0, i64 0, i64 0)
  br label %%unlock
unlock:
  call void @__va_bd_unlock(ptr %%node)
  br label %%done
done:
  ret void
}

define void @__va_backdrop_release_wake(ptr %%node) {
entry:
  %%isnull = icmp eq ptr %%node, null
  br i1 %%isnull, label %%done, label %%lock
lock:
  call void @__va_bd_lock(ptr %%node)
  %%wslot = getelementptr i8, ptr %%node, i64 40
  %%watchers = load i64, ptr %%wslot
  %%busy = icmp sgt i64 %%watchers, 0
  br i1 %%busy, label %%unlock, label %%check_fd
check_fd:
  %%slot = getelementptr i8, ptr %%node, i64 24
  %%fd = load atomic i64, ptr %%slot acquire, align 8
  %%have = icmp sge i64 %%fd, 0
  br i1 %%have, label %%close_fd, label %%unlock
close_fd:
  store atomic i64 -1, ptr %%slot release, align 8
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%fd, i64 0, i64 0, i64 0, i64 0, i64 0)
  br label %%unlock
unlock:
  call void @__va_bd_unlock(ptr %%node)
  br label %%done
done:
  ret void
}

define void @__va_bd_register(ptr %%node) {
entry:
  br label %%loop
loop:
  %%cur = phi ptr [%%node, %%entry], [%%parent, %%body]
  %%isnull = icmp eq ptr %%cur, null
  br i1 %%isnull, label %%done, label %%body
body:
  %%wslot = getelementptr i8, ptr %%cur, i64 40
  %%old = atomicrmw add ptr %%wslot, i64 1 acq_rel, align 8
  %%wake = call i64 @__va_backdrop_ensure_wake(ptr %%cur)
  %%pslot = getelementptr i8, ptr %%cur, i64 8
  %%parent = load ptr, ptr %%pslot
  br label %%loop
done:
  ret void
}

define void @__va_bd_unregister(ptr %%node) {
entry:
  br label %%loop
loop:
  %%cur = phi ptr [%%node, %%entry], [%%parent, %%next]
  %%isnull = icmp eq ptr %%cur, null
  br i1 %%isnull, label %%done, label %%body
body:
  %%wslot = getelementptr i8, ptr %%cur, i64 40
  %%old = atomicrmw sub ptr %%wslot, i64 1 acq_rel, align 8
  %%last = icmp eq i64 %%old, 1
  %%state = load atomic i64, ptr %%cur acquire, align 8
  %%closed = icmp eq i64 %%state, 2
  %%release = and i1 %%last, %%closed
  br i1 %%release, label %%rel, label %%next
rel:
  call void @__va_backdrop_release_wake(ptr %%cur)
  br label %%next
next:
  %%pslot = getelementptr i8, ptr %%cur, i64 8
  %%parent = load ptr, ptr %%pslot
  br label %%loop
done:
  ret void
}

define i64 @__va_bd_deadline(ptr %%node) {
entry:
  br label %%loop
loop:
  %%cur = phi ptr [%%node, %%entry], [%%parent, %%body]
  %%best = phi i64 [0, %%entry], [%%best_next, %%body]
  %%isnull = icmp eq ptr %%cur, null
  br i1 %%isnull, label %%done, label %%body
body:
  %%dslot = getelementptr i8, ptr %%cur, i64 16
  %%dl = load i64, ptr %%dslot
  %%has = icmp ne i64 %%dl, 0
  %%better = icmp slt i64 %%dl, %%best
  %%take = and i1 %%has, %%better
  %%first = icmp eq i64 %%best, 0
  %%take2 = and i1 %%has, %%first
  %%use = or i1 %%take, %%take2
  %%best_next = select i1 %%use, i64 %%dl, i64 %%best
  %%pslot = getelementptr i8, ptr %%cur, i64 8
  %%parent = load ptr, ptr %%pslot
  br label %%loop
done:
  %%result = phi i64 [%%best, %%loop]
  ret i64 %%result
}

define i64 @__va_bd_depth(ptr %%node) {
entry:
  br label %%loop
loop:
  %%cur = phi ptr [%%node, %%entry], [%%parent, %%body]
  %%count = phi i64 [0, %%entry], [%%next, %%body]
  %%isnull = icmp eq ptr %%cur, null
  br i1 %%isnull, label %%done, label %%body
body:
  %%next = add i64 %%count, 1
  %%pslot = getelementptr i8, ptr %%cur, i64 8
  %%parent = load ptr, ptr %%pslot
  br label %%loop
done:
  %%result = phi i64 [%%count, %%loop]
  ret i64 %%result
}

define i64 @__va_bd_wait(ptr %%node, i64 %%fd, i64 %%events, i64 %%extra_deadline) {
entry:
  %%depth = call i64 @__va_bd_depth(ptr %%node)
  %%nfds_max = add i64 %%depth, 1
  %%bytes = mul i64 %%nfds_max, 8
  %%fds = alloca i8, i64 %%bytes
  %%ts = alloca { i64, i64 }
  br label %%loop
loop:
  %%kind = call i32 @__va_backdrop_done_kind(ptr %%node)
  %%done = icmp ne i32 %%kind, 0
  br i1 %%done, label %%kind_out, label %%timing
kind_out:
  %%kind64 = sext i32 %%kind to i64
  ret i64 %%kind64
timing:
  %%now = call i64 @__va_now_ns()
  %%has_extra = icmp ne i64 %%extra_deadline, 0
  %%extra_left = sub i64 %%extra_deadline, %%now
  %%extra_done = icmp sle i64 %%extra_left, 0
  %%extra_expired = and i1 %%has_extra, %%extra_done
  br i1 %%extra_expired, label %%timeout_out, label %%build
timeout_out:
  ret i64 3
build:
  %%has_fd = icmp sge i64 %%fd, 0
  %%fd_count = select i1 %%has_fd, i64 1, i64 0
  br i1 %%has_fd, label %%store_fd, label %%chain_init
store_fd:
  %%fd32 = trunc i64 %%fd to i32
  store i32 %%fd32, ptr %%fds
  %%ev_slot = getelementptr i8, ptr %%fds, i64 4
  %%ev16 = trunc i64 %%events to i16
  store i16 %%ev16, ptr %%ev_slot
  %%rev_slot = getelementptr i8, ptr %%fds, i64 6
  store i16 0, ptr %%rev_slot
  br label %%chain_init
chain_init:
  br label %%chain
chain:
  %%cur = phi ptr [%%node, %%chain_init], [%%parent, %%store_wake], [%%parent2, %%skip_wake]
  %%idx = phi i64 [%%fd_count, %%chain_init], [%%next_idx, %%store_wake], [%%next_idx2, %%skip_wake]
  %%missing = phi i1 [false, %%chain_init], [%%missing_next2, %%store_wake], [%%missing_next2, %%skip_wake]
  %%isnull = icmp eq ptr %%cur, null
  br i1 %%isnull, label %%poll, label %%chain_body
chain_body:
  %%wslot = getelementptr i8, ptr %%cur, i64 24
  %%wake_fd = load atomic i64, ptr %%wslot acquire, align 8
  %%have_wake = icmp sge i64 %%wake_fd, 0
  %%missing_next2 = select i1 %%have_wake, i1 %%missing, i1 true
  br i1 %%have_wake, label %%store_wake, label %%skip_wake
store_wake:
  %%off = mul i64 %%idx, 8
  %%slot = getelementptr i8, ptr %%fds, i64 %%off
  %%wake32 = trunc i64 %%wake_fd to i32
  store i32 %%wake32, ptr %%slot
  %%wev = getelementptr i8, ptr %%slot, i64 4
  store i16 1, ptr %%wev
  %%wrev = getelementptr i8, ptr %%slot, i64 6
  store i16 0, ptr %%wrev
  %%next_idx = add i64 %%idx, 1
  %%pslot = getelementptr i8, ptr %%cur, i64 8
  %%parent = load ptr, ptr %%pslot
  br label %%chain
skip_wake:
  %%next_idx2 = add i64 %%idx, 0
  %%pslot2 = getelementptr i8, ptr %%cur, i64 8
  %%parent2 = load ptr, ptr %%pslot2
  br label %%chain
poll:
  %%nfds = phi i64 [%%idx, %%chain]
  %%any_missing = phi i1 [%%missing, %%chain]
  %%deadline = call i64 @__va_bd_deadline(ptr %%node)
  %%now2 = call i64 @__va_now_ns()
  %%has_dl = icmp ne i64 %%deadline, 0
  %%dl_left = sub i64 %%deadline, %%now2
  %%extra_left2 = sub i64 %%extra_deadline, %%now2
  %%both = and i1 %%has_dl, %%has_extra
  %%dl_smaller = icmp slt i64 %%dl_left, %%extra_left2
  %%both_cap = select i1 %%dl_smaller, i64 %%dl_left, i64 %%extra_left2
  %%one_cap = select i1 %%has_dl, i64 %%dl_left, i64 %%extra_left2
  %%any_cap = or i1 %%has_dl, %%has_extra
  %%cap0 = select i1 %%both, i64 %%both_cap, i64 %%one_cap
  %%cap = select i1 %%any_cap, i64 %%cap0, i64 -1
  %%cap_over_slice = icmp sgt i64 %%cap, 10000000
  %%slice_needed = and i1 %%any_missing, %%cap_over_slice
  %%cap_no_deadline = icmp slt i64 %%cap, 0
  %%slice_needed2 = and i1 %%any_missing, %%cap_no_deadline
  %%use_slice = or i1 %%slice_needed, %%slice_needed2
  %%cap_final = select i1 %%use_slice, i64 10000000, i64 %%cap
  %%has_cap = icmp sge i64 %%cap_final, 0
  br i1 %%has_cap, label %%set_ts, label %%do_poll
set_ts:
  %%sec = sdiv i64 %%cap_final, 1000000000
  %%nsec = srem i64 %%cap_final, 1000000000
  store i64 %%sec, ptr %%ts
  %%nsec_slot = getelementptr { i64, i64 }, ptr %%ts, i32 0, i32 1
  store i64 %%nsec, ptr %%nsec_slot
  br label %%do_poll
do_poll:
  %%ts_i = ptrtoint ptr %%ts to i64
  %%ts_arg = select i1 %%has_cap, i64 %%ts_i, i64 0
  %%fds_i = ptrtoint ptr %%fds to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%fds_i, i64 %%nfds, i64 %%ts_arg, i64 0, i64 0, i64 0)
  %%intr = icmp eq i64 %%r, -4
  br i1 %%intr, label %%loop, label %%check_r
check_r:
  %%failed = icmp slt i64 %%r, 0
  br i1 %%failed, label %%err_out, label %%check_ready
err_out:
  ret i64 %%r
check_ready:
  %%timed_out = icmp eq i64 %%r, 0
  br i1 %%timed_out, label %%loop, label %%scan
scan:
  br i1 %%has_fd, label %%scan_fd, label %%loop
scan_fd:
  %%rev_slot2 = getelementptr i8, ptr %%fds, i64 6
  %%rev = load i16, ptr %%rev_slot2
  %%rev64 = zext i16 %%rev to i64
  %%nval = and i64 %%rev64, 32
  %%is_nval = icmp ne i64 %%nval, 0
  br i1 %%is_nval, label %%nval_out, label %%fd_ready
nval_out:
  ret i64 -9
fd_ready:
  %%any_rev = icmp ne i64 %%rev64, 0
  br i1 %%any_rev, label %%ready_out, label %%loop
ready_out:
  ret i64 0
}

define i1 @__va_bd_is_regular(i64 %%fd) {
entry:
  %%stat = alloca [144 x i8]
  %%stat_i = ptrtoint ptr %%stat to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%fd, i64 %%stat_i, i64 0, i64 0, i64 0, i64 0)
  %%failed = icmp slt i64 %%r, 0
  br i1 %%failed, label %%no, label %%check
check:
  %%mode_slot = getelementptr i8, ptr %%stat, i64 %d
  %%mode = load i32, ptr %%mode_slot
  %%kind = and i32 %%mode, 61440
  %%regular = icmp eq i32 %%kind, 32768
  ret i1 %%regular
no:
  ret i1 false
}

define i64 @__va_bd_kind_code(ptr %%node) {
entry:
  %%kind = call i32 @__va_backdrop_done_kind(ptr %%node)
  %%is_cancel = icmp eq i32 %%kind, 1
  %%is_deadline = icmp eq i32 %%kind, 2
  %%a = select i1 %%is_cancel, i64 -10001, i64 0
  %%b = select i1 %%is_deadline, i64 -10002, i64 %%a
  ret i64 %%b
}
|}
    n.eventfd2 n.write n.close n.ppoll n.fstat n.mode_off
