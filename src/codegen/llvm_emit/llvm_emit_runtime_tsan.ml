open Va_base

(* Thread sanitizer: vector-clock race detector over instrumented
   pointer loads/stores. Shadow table keeps the last writer and last
   reader (thread id + that thread's clock at the access) per address
   slot; an access races when the other thread's recorded clock is not
   in the current thread's happens-before past. Spawn copies the
   parent clock to the child, join/scope-exit merges the child clock
   back. Limits: last-access only (some races missed), 64 threads,
   accesses through uninstrumented code (extern calls, atomics) are
   not tracked. *)

let stubs =
  {|
define void @__va_tsan_access(ptr %p, i32 %is_write) {
entry:
  ret void
}
define void @__va_tsan_spawn(ptr %state) {
entry:
  ret void
}
define void @__va_tsan_child(ptr %state) {
entry:
  ret void
}
define void @__va_tsan_join(ptr %state) {
entry:
  ret void
}
|}

let emit ?(sanitize = []) (t : Target.t) =
  if
    (not (List.mem "thread" sanitize))
    || not (Llvm_emit_thread.is_linux_x86_64 t)
  then stubs
  else
    {|
@__va_tsan_tid = internal thread_local(localexec) global i32 0
@__va_tsan_next = internal global i32 1
@__va_tsan_lock = internal global i32 0
@__va_tsan_clocks = internal global [4096 x i64] zeroinitializer
@__va_tsan_saddr = internal global [16384 x i64] zeroinitializer
@__va_tsan_swtid = internal global [16384 x i32] zeroinitializer
@__va_tsan_swclock = internal global [16384 x i64] zeroinitializer
@__va_tsan_srtid = internal global [16384 x i32] zeroinitializer
@__va_tsan_srclock = internal global [16384 x i64] zeroinitializer
@__va_tsan_msg = private unnamed_addr constant [97 x i8] c"sanitizer: data race: two threads accessed the same memory without synchronization between them\0A\00"
define void @__va_tsan_lock_acquire() {
entry:
  br label %loop
loop:
  %old = atomicrmw xchg ptr @__va_tsan_lock, i32 1 acquire, align 4
  %got = icmp eq i32 %old, 0
  br i1 %got, label %done, label %spin
spin:
  call void @__va_spin_hint()
  br label %loop
done:
  ret void
}
define void @__va_tsan_lock_release() {
entry:
  store atomic i32 0, ptr @__va_tsan_lock release, align 4
  ret void
}
define ptr @__va_tsan_clock_slot(i32 %tid, i32 %other) {
entry:
  %t64 = sext i32 %tid to i64
  %o64 = sext i32 %other to i64
  %row = mul i64 %t64, 64
  %idx = add i64 %row, %o64
  %slot = getelementptr [4096 x i64], ptr @__va_tsan_clocks, i64 0, i64 %idx
  ret ptr %slot
}
define void @__va_tsan_race() {
entry:
  call void @__va_tsan_lock_release()
  call void @__va_color_label(ptr @__va_tsan_msg, i64 11, i64 96)
  call void @__va_write(ptr @__va_str_newline, i64 1)
  call void @__va_exit(i32 101)
  ret void
}
define void @__va_tsan_access(ptr %p, i32 %is_write) {
entry:
  %isnull = icmp eq ptr %p, null
  br i1 %isnull, label %done, label %go
go:
  call void @__va_tsan_lock_acquire()
  %me = load i32, ptr @__va_tsan_tid
  %my = call ptr @__va_tsan_clock_slot(i32 %me, i32 %me)
  %tick0 = load i64, ptr %my
  %tick = add i64 %tick0, 1
  store i64 %tick, ptr %my
  %addr = ptrtoint ptr %p to i64
  %shifted = lshr i64 %addr, 3
  %hash = and i64 %shifted, 16383
  br label %probe
probe:
  %i = phi i64 [%hash, %go], [%nexti, %probe_next]
  %tries = phi i64 [0, %go], [%tries1, %probe_next]
  %ap = getelementptr [16384 x i64], ptr @__va_tsan_saddr, i64 0, i64 %i
  %saddr = load i64, ptr %ap
  %empty = icmp eq i64 %saddr, 0
  %same = icmp eq i64 %saddr, %addr
  %hit = or i1 %empty, %same
  br i1 %hit, label %check, label %probe_next
probe_next:
  %nexti0 = add i64 %i, 1
  %nexti = and i64 %nexti0, 16383
  %tries1 = add i64 %tries, 1
  %giveup = icmp sge i64 %tries1, 64
  br i1 %giveup, label %release, label %probe
check:
  store i64 %addr, ptr %ap
  %wtp = getelementptr [16384 x i32], ptr @__va_tsan_swtid, i64 0, i64 %i
  %wtid = load i32, ptr %wtp
  %wcp = getelementptr [16384 x i64], ptr @__va_tsan_swclock, i64 0, i64 %i
  %wclock = load i64, ptr %wcp
  %rtp = getelementptr [16384 x i32], ptr @__va_tsan_srtid, i64 0, i64 %i
  %rtid = load i32, ptr %rtp
  %rcp = getelementptr [16384 x i64], ptr @__va_tsan_srclock, i64 0, i64 %i
  %rclock = load i64, ptr %rcp
  %wother = icmp ne i32 %wtid, %me
  %wseen_slot = call ptr @__va_tsan_clock_slot(i32 %me, i32 %wtid)
  %wseen = load i64, ptr %wseen_slot
  %wbefore = icmp sge i64 %wseen, %wclock
  %wrace0 = and i1 %wother, %wbefore
  %wrace = xor i1 %wrace0, %wother
  br i1 %wrace, label %race, label %rcheck
rcheck:
  %writing = icmp ne i32 %is_write, 0
  %rother = icmp ne i32 %rtid, %me
  %rseen_slot = call ptr @__va_tsan_clock_slot(i32 %me, i32 %rtid)
  %rseen = load i64, ptr %rseen_slot
  %rbefore = icmp sge i64 %rseen, %rclock
  %rrace0 = and i1 %writing, %rother
  %rrace1 = and i1 %rrace0, %rbefore
  %rrace = xor i1 %rrace1, %rrace0
  br i1 %rrace, label %race, label %update
update:
  br i1 %writing, label %upd_write, label %upd_read
upd_write:
  store i32 %me, ptr %wtp
  store i64 %tick, ptr %wcp
  br label %release
upd_read:
  store i32 %me, ptr %rtp
  store i64 %tick, ptr %rcp
  br label %release
race:
  call void @__va_tsan_race()
  br label %release
release:
  call void @__va_tsan_lock_release()
  br label %done
done:
  ret void
}
define void @__va_tsan_spawn(ptr %state) {
entry:
  %child = atomicrmw add ptr @__va_tsan_next, i32 1 monotonic, align 4
  %wrapped = and i32 %child, 63
  %tidp = getelementptr i8, ptr %state, i64 61456
  store i32 %wrapped, ptr %tidp
  %me = load i32, ptr @__va_tsan_tid
  br label %copy
copy:
  %i = phi i32 [0, %entry], [%next, %copy]
  %dst = call ptr @__va_tsan_clock_slot(i32 %wrapped, i32 %i)
  %src = call ptr @__va_tsan_clock_slot(i32 %me, i32 %i)
  %v = load i64, ptr %src
  store i64 %v, ptr %dst
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, 64
  br i1 %more, label %copy, label %done
done:
  ret void
}
define void @__va_tsan_child(ptr %state) {
entry:
  %tidp = getelementptr i8, ptr %state, i64 61456
  %tid = load i32, ptr %tidp
  store i32 %tid, ptr @__va_tsan_tid
  ret void
}
define void @__va_tsan_join(ptr %state) {
entry:
  %tidp = getelementptr i8, ptr %state, i64 61456
  %child = load i32, ptr %tidp
  %me = load i32, ptr @__va_tsan_tid
  %same = icmp eq i32 %child, %me
  br i1 %same, label %done, label %merge
merge:
  %i = phi i32 [0, %entry], [%next, %merge]
  %dst = call ptr @__va_tsan_clock_slot(i32 %me, i32 %i)
  %src = call ptr @__va_tsan_clock_slot(i32 %child, i32 %i)
  %cur = load i64, ptr %dst
  %v = load i64, ptr %src
  %bigger = icmp sgt i64 %v, %cur
  %merged = select i1 %bigger, i64 %v, i64 %cur
  store i64 %merged, ptr %dst
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, 64
  br i1 %more, label %merge, label %done
done:
  ret void
}
|}
