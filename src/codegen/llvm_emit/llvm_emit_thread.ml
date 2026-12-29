open Va_base

(* Real 1:1 OS threads on Linux x86_64 via clone(2), no libc/pthread
   (D-CON-1, D-SYS-3). State block layout (65536 bytes, mmap):
   0 panic i32, 4 done i32 (futex word), 8 detached i32, 12 lock i32,
   16 stack ptr, 24 tls ptr, 64 result (16 KiB), 16384 args,
   61440 closure fn, 61448 closure env, 61456 tsan tid,
   61464 kernel child tid (cleartid futex word). Stack 1 MiB, TLS area 128 KiB with FS at +64 KiB so
   thread_local(localexec) panic/errno slots and libc TLS offsets both
   land inside zeroed memory. Other targets: clone returns -1 and spawn
   surfaces a panic-tagged handle instead of running synchronously. *)

let is_linux_x86_64 (t : Target.t) =
  (not t.freestanding) && t.os = Target.Linux
  && (t.arch = Target.X86_64 || t.arch = Target.Aarch64)

let errno_symbol (t : Target.t) =
  match t.os with
  | Target.Macos | Target.Freebsd -> Some "__error"
  | Target.Linux -> Some "__errno_location"
  | Target.Windows | Target.Wasi | Target.Freestanding -> None

(* Errno capture alone, for freestanding builds that omit the hosted
   thread runtime but still link stdlib bodies with extern calls. *)
let emit_errno (t : Target.t) =
  let tls = if is_linux_x86_64 t then "thread_local(localexec) " else "" in
  let errno_fns =
    match
      if t.freestanding || t.os = Target.Freestanding then None
      else errno_symbol t
    with
    | Some sym ->
        Printf.sprintf
          {|declare extern_weak ptr @%s()
define void @__va_errno_capture() {
entry:
  %%isnull = icmp eq ptr @%s, null
  br i1 %%isnull, label %%done, label %%go
go:
  %%p = call ptr @%s()
  %%v = load i32, ptr %%p
  store i32 %%v, ptr @__va_captured_errno
  br label %%done
done:
  ret void
}
|}
          sym sym sym
    | None -> "define void @__va_errno_capture() {\nentry:\n  ret void\n}\n"
  in
  String.concat ""
    [
      Printf.sprintf "@__va_captured_errno = internal %sglobal i32 0\n" tls;
      errno_fns;
      "define i32 @__va_captured_errno_value() {\n\
       entry:\n\
      \  %v = load i32, ptr @__va_captured_errno\n\
      \  ret i32 %v\n\
       }\n";
    ]

let emit (t : Target.t) =
  let tls = if is_linux_x86_64 t then "thread_local(localexec) " else "" in
  let thread_fns =
    if t.arch = Target.X86_64 && t.os = Target.Linux then
      {|
define i64 @__va_clone(ptr %stack) {
entry:
  %tid = call i64 asm sideeffect "mov $$56, %eax\0A\09mov $$19205888, %edi\0A\09xor %edx, %edx\0A\09mov 48(%rsi), %r10\0A\09xor %r8d, %r8d\0A\09syscall\0A\09test %rax, %rax\0A\09jnz 2f\0A\09mov 16(%rsp), %rsi\0A\09mov $$4098, %edi\0A\09mov $$158, %eax\0A\09syscall\0A\09mov %rsi, %fs:0\0A\09pop %rax\0A\09pop %rdi\0A\09mov %rdi, %rbx\0A\09mov 8(%rsp), %r12\0A\09mov 16(%rsp), %r13\0A\09mov 24(%rsp), %r15\0A\09add $$40, %rsp\0A\09call *%rax\0A\09mov %eax, %r14d\0A\09test %eax, %eax\0A\09je 3f\0A\09mov $$11, %eax\0A\09mov %r12, %rdi\0A\09mov $$1052672, %esi\0A\09syscall\0A\09mov $$11, %eax\0A\09mov %r13, %rdi\0A\09mov $$131072, %esi\0A\09syscall\0A\09mov $$11, %eax\0A\09mov %r15, %rdi\0A\09mov $$8192, %esi\0A\09syscall\0A\09cmp $$2, %r14d\0A\09je 4f\0A\09xor %edi, %edi\0A\09mov $$60, %eax\0A\09syscall\0A\09ud2\0A\094:\0A\09mov $$101, %edi\0A\09mov $$231, %eax\0A\09syscall\0A\09ud2\0A\093:\0A\09xor %edi, %edi\0A\09mov $$60, %eax\0A\09syscall\0A\09ud2\0A\092:", "={rax},{rsi},~{rdi},~{rdx},~{r8},~{r10},~{rcx},~{r11},~{rbx},~{r12},~{r13},~{r14},~{r15},~{memory},~{flags}"(ptr %stack)
  ret i64 %tid
}
define void @__va_futex_wait(ptr %addr, i32 %val) {
entry:
  br label %loop
loop:
  %cur = load atomic i32, ptr %addr acquire, align 4
  %done = icmp ne i32 %cur, %val
  br i1 %done, label %out, label %wait
wait:
  %a = ptrtoint ptr %addr to i64
  %val64 = sext i32 %val to i64
  %r = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},{rdx},{r10},~{rcx},~{r11},~{memory}"(i64 202, i64 %a, i64 0, i64 %val64, i64 0)
  br label %loop
out:
  ret void
}
define void @__va_futex_wake(ptr %addr) {
entry:
  %a = ptrtoint ptr %addr to i64
  %r = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},{rdx},~{rcx},~{r11},~{memory}"(i64 202, i64 %a, i64 1, i64 1)
  ret void
}
define void @__va_futex_wait_timeout(ptr %addr, i32 %val, i64 %ns) {
entry:
  %ts = alloca { i64, i64 }
  store i64 0, ptr %ts
  %nsp = getelementptr { i64, i64 }, ptr %ts, i32 0, i32 1
  store i64 %ns, ptr %nsp
  %a = ptrtoint ptr %addr to i64
  %val64 = sext i32 %val to i64
  %r = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},{rdx},{r10},~{rcx},~{r11},~{memory}"(i64 202, i64 %a, i64 0, i64 %val64, ptr %ts)
  ret void
}
|}
    else if t.arch = Target.Aarch64 && t.os = Target.Linux then
      {|
define i64 @__va_clone(ptr %stack) {
entry:
  %tid = call i64 asm sideeffect "mov x8, #220\0A\09ldr x0, =19205888\0A\09mov x2, #0\0A\09ldr x3, [x1, #48]\0A\09mov x4, #0\0A\09svc #0\0A\09cbnz x0, 2f\0A\09ldr x9, [sp]\0A\09ldr x23, [sp, #8]\0A\09ldr x10, [sp, #16]\0A\09msr tpidr_el0, x10\0A\09ldr x19, [sp, #24]\0A\09ldr x20, [sp, #32]\0A\09ldr x21, [sp, #40]\0A\09add sp, sp, #56\0A\09mov x0, x23\0A\09blr x9\0A\09mov x22, x0\0A\09cbz x22, 3f\0A\09mov x8, #215\0A\09mov x0, x19\0A\09ldr x1, =1052672\0A\09svc #0\0A\09mov x8, #215\0A\09mov x0, x20\0A\09ldr x1, =131072\0A\09svc #0\0A\09mov x8, #215\0A\09mov x0, x21\0A\09mov x1, #8192\0A\09svc #0\0A\09cmp x22, #2\0A\09b.eq 4f\0A\09mov x0, #0\0A\09mov x8, #93\0A\09svc #0\0A\09brk #0\0A\094:\0A\09mov x0, #101\0A\09mov x8, #94\0A\09svc #0\0A\09brk #0\0A\093:\0A\09mov x0, #0\0A\09mov x8, #93\0A\09svc #0\0A\09brk #0\0A\092:", "={x0},{x1},~{x2},~{x3},~{x4},~{x8},~{x9},~{x10},~{x19},~{x20},~{x21},~{x22},~{x23},~{memory}"(ptr %stack)
  ret i64 %tid
}
define void @__va_futex_wait(ptr %addr, i32 %val) {
entry:
  br label %loop
loop:
  %cur = load atomic i32, ptr %addr acquire, align 4
  %done = icmp ne i32 %cur, %val
  br i1 %done, label %out, label %wait
wait:
  %a = ptrtoint ptr %addr to i64
  %val64 = sext i32 %val to i64
  %r = call i64 asm sideeffect "svc #0", "={x0},{x8},{x0},{x1},{x2},{x3},~{memory}"(i64 98, i64 %a, i64 0, i64 %val64, i64 0)
  br label %loop
out:
  ret void
}
define void @__va_futex_wake(ptr %addr) {
entry:
  %a = ptrtoint ptr %addr to i64
  %r = call i64 asm sideeffect "svc #0", "={x0},{x8},{x0},{x1},{x2},~{memory}"(i64 98, i64 %a, i64 1, i64 1)
  ret void
}
define void @__va_futex_wait_timeout(ptr %addr, i32 %val, i64 %ns) {
entry:
  %ts = alloca { i64, i64 }
  store i64 0, ptr %ts
  %nsp = getelementptr { i64, i64 }, ptr %ts, i32 0, i32 1
  store i64 %ns, ptr %nsp
  %a = ptrtoint ptr %addr to i64
  %val64 = sext i32 %val to i64
  %r = call i64 asm sideeffect "svc #0", "={x0},{x8},{x0},{x1},{x2},{x3},~{memory}"(i64 98, i64 %a, i64 0, i64 %val64, ptr %ts)
  ret void
}
|}
    else
      {|
define i64 @__va_clone(ptr %stack) {
entry:
  ret i64 -1
}
define void @__va_futex_wait(ptr %addr, i32 %val) {
entry:
  ret void
}
define void @__va_futex_wake(ptr %addr) {
entry:
  ret void
}
define void @__va_futex_wait_timeout(ptr %addr, i32 %val, i64 %ns) {
entry:
  ret void
}
|}
  in
  (* With a Linux libc linked, spawning goes through pthread_create
     so the child gets a real libc TLS block: errno, stdio locks, and
     the stack canary all work in spawned threads. The clone path
     stays for no-libc builds, where VA sets up TLS itself. The
     pthread is detached immediately; VA join/detach semantics live
     in the state block and its futex word, as with clone. *)
  let thread_fns =
    if Target.uses_libc t && t.os = Target.Linux then
      let renamed =
        let needle = "define i64 @__va_clone(ptr %stack)" in
        match String.index_opt thread_fns 'd' with
        | _ -> (
            let n = String.length needle and m = String.length thread_fns in
            let rec find i =
              if i + n > m then None
              else if String.sub thread_fns i n = needle then Some i
              else find (i + 1)
            in
            match find 0 with
            | Some i ->
                String.sub thread_fns 0 i
                ^ "define i64 @__va_clone_raw(ptr %stack)"
                ^ String.sub thread_fns (i + n) (m - i - n)
            | None -> thread_fns)
      in
      renamed
      ^ {|
declare i32 @pthread_create(ptr, ptr, ptr, ptr)
declare i32 @pthread_detach(i64)

define ptr @__va_pthread_entry(ptr %stack) {
entry:
  %tramp_slot = getelementptr i8, ptr %stack, i64 0
  %tramp = load ptr, ptr %tramp_slot
  %state_slot = getelementptr i8, ptr %stack, i64 8
  %state = load ptr, ptr %state_slot
  %code = call i32 %tramp(ptr %state)
  %joined = icmp eq i32 %code, 0
  br i1 %joined, label %done, label %detached
detached:
  %stack_base_slot = getelementptr i8, ptr %state, i64 32
  %stack_base = load ptr, ptr %stack_base_slot
  %tls_slot = getelementptr i8, ptr %state, i64 24
  %tls = load ptr, ptr %tls_slot
  %alt_slot = getelementptr i8, ptr %state, i64 56
  %alt = load ptr, ptr %alt_slot
  call void @__va_free_untracked(ptr %stack_base, i64 1052672)
  call void @__va_free_untracked(ptr %tls, i64 131072)
  call void @__va_free_untracked(ptr %alt, i64 8192)
  call void @__va_free_untracked(ptr %state, i64 65536)
  %panicked = icmp eq i32 %code, 2
  br i1 %panicked, label %panic, label %done
panic:
  call void @__va_exit(i32 101)
  br label %done
done:
  ret ptr null
}

define i64 @__va_clone(ptr %stack) {
entry:
  %tid_slot = alloca i64
  %rc = call i32 @pthread_create(ptr %tid_slot, ptr null, ptr @__va_pthread_entry, ptr %stack)
  %failed = icmp ne i32 %rc, 0
  br i1 %failed, label %fail, label %ok
fail:
  ret i64 -1
ok:
  %tid = load i64, ptr %tid_slot
  %ignored = call i32 @pthread_detach(i64 %tid)
  ret i64 1
}
|}
    else thread_fns
  in
  String.concat ""
    [
      emit_errno t;
      (if is_linux_x86_64 t then
         "@__va_tls_main = internal global [131072 x i8] zeroinitializer\n"
       else "");
      thread_fns;
      (match t.arch with
      | Target.X86_64 | Target.X86 ->
          "define void @__va_spin_hint() {\n\
           entry:\n\
          \  call void asm sideeffect \"pause\", \"~{memory}\"()\n\
          \  ret void\n\
           }\n"
      | Target.Aarch64 ->
          "define void @__va_spin_hint() {\n\
           entry:\n\
          \  call void asm sideeffect \"yield\", \"~{memory}\"()\n\
          \  ret void\n\
           }\n"
      | Target.Riscv64 | Target.Arm | Target.Wasm32 ->
          "define void @__va_spin_hint() {\nentry:\n  ret void\n}\n");
      {|
define void @__va_state_lock(ptr %state) {
entry:
  %lp = getelementptr i8, ptr %state, i64 12
  br label %loop
loop:
  %old = atomicrmw xchg ptr %lp, i32 1 seq_cst, align 4
  %got = icmp eq i32 %old, 0
  br i1 %got, label %out, label %spin
spin:
  call void @__va_spin_hint()
  br label %loop
out:
  ret void
}
define void @__va_state_unlock(ptr %state) {
entry:
  %lp = getelementptr i8, ptr %state, i64 12
  store atomic i32 0, ptr %lp release, align 4
  ret void
}
define void @__va_panic_snapshot(ptr %state) {
entry:
  %panic = load i32, ptr @__va_panic_flag
  %ispanic = icmp ne i32 %panic, 0
  br i1 %ispanic, label %copy, label %done
copy:
  %msg = load ptr, ptr @__va_panic_msg
  %msglen64 = load i64, ptr @__va_panic_msg_len
  %msgcap = icmp ugt i64 %msglen64, 511
  %msglen = select i1 %msgcap, i64 511, i64 %msglen64
  %msgdst = getelementptr i8, ptr %state, i64 4096
  call void @memcpy(ptr %msgdst, ptr %msg, i64 %msglen)
  %msglenp = getelementptr i8, ptr %state, i64 2064
  store i64 %msglen, ptr %msglenp
  %loc = load ptr, ptr @__va_panic_loc
  %loclen64 = load i64, ptr @__va_panic_loc_len
  %loccap = icmp ugt i64 %loclen64, 255
  %loclen = select i1 %loccap, i64 255, i64 %loclen64
  %hasloc = icmp ne ptr %loc, null
  %loclen2 = select i1 %hasloc, i64 %loclen, i64 0
  %locdst = getelementptr i8, ptr %state, i64 4608
  call void @memcpy(ptr %locdst, ptr %loc, i64 %loclen2)
  %loclenp = getelementptr i8, ptr %state, i64 2072
  store i64 %loclen2, ptr %loclenp
  br label %done
done:
  ret void
}
define void @__va_panic_print_state(ptr %state) {
entry:
  %msglenp = getelementptr i8, ptr %state, i64 2064
  %msglen = load i64, ptr %msglenp
  %hasmsg = icmp ne i64 %msglen, 0
  br i1 %hasmsg, label %fromstate, label %fromtls
fromstate:
  call void @__va_color_red()
  call void @__va_write(ptr @__va_str_panic_prefix, i64 19)
  call void @__va_color_reset()
  %msgdst = getelementptr i8, ptr %state, i64 4096
  call void @__va_write_str(ptr %msgdst, i64 %msglen)
  %loclenp = getelementptr i8, ptr %state, i64 2072
  %loclen = load i64, ptr %loclenp
  %hasloc = icmp ne i64 %loclen, 0
  br i1 %hasloc, label %printloc, label %newline
printloc:
  call void @__va_write(ptr @__va_str_at, i64 4)
  %locdst = getelementptr i8, ptr %state, i64 4608
  call void @__va_write_str(ptr %locdst, i64 %loclen)
  br label %newline
newline:
  call void @__va_color_reset()
  call void @__va_write(ptr @__va_str_newline, i64 1)
  ret void
fromtls:
  call void @__va_panic_print()
  ret void
}
define i32 @__va_thread_finish(ptr %state) {
entry:
  call void @__va_panic_snapshot(ptr %state)
  call void @__va_state_lock(ptr %state)
  %panic = load i32, ptr @__va_panic_flag
  store i32 %panic, ptr %state
  %dp = getelementptr i8, ptr %state, i64 8
  %detached = load i32, ptr %dp
  %donep = getelementptr i8, ptr %state, i64 4
  store atomic i32 1, ptr %donep release, align 4
  call void @__va_state_unlock(ptr %state)
  call void @__va_futex_wake(ptr %donep)
  %isdet = icmp ne i32 %detached, 0
  br i1 %isdet, label %det, label %joined
det:
  %tidp = getelementptr i8, ptr %state, i64 61464
  %tid = load atomic i32, ptr %tidp acquire, align 4
  %cloneowned = icmp ne i32 %tid, 0
  br i1 %cloneowned, label %push, label %counted
push:
  call void @__va_detached_lock_acquire()
  %head = load ptr, ptr @__va_detached_states
  %nextp = getelementptr i8, ptr %state, i64 40
  store ptr %head, ptr %nextp
  store ptr %state, ptr @__va_detached_states
  call void @__va_detached_lock_release()
  br label %counted
counted:
  %old = atomicrmw sub ptr @__va_detached_live, i32 1 monotonic, align 4
  call void @__va_futex_wake(ptr @__va_detached_live)
  %ispanic = icmp ne i32 %panic, 0
  br i1 %ispanic, label %print, label %clean
print:
  call void @__va_panic_print_state(ptr %state)
  ret i32 2
clean:
  ret i32 1
joined:
  ret i32 0
}
|};
      (* Backdrop cancellation nodes: {state i64, parent ptr,
         deadline_ns i64}. Root is a null node (never cancelled).
         child/with_cancel allocate a node linked to the parent;
         is_done walks the parent chain. *)
      {|
define ptr @__va_alloc_checked(i64 %size) {
entry:
  %p = call ptr @__va_alloc_untracked(i64 %size)
  %isnull = icmp eq ptr %p, null
  br i1 %isnull, label %oom, label %done
oom:
  call void @__va_color_label(ptr @__va_str_oom, i64 19, i64 32)
  call void @__va_write(ptr @__va_str_newline, i64 1)
  call void @__va_exit(i32 101)
  br label %done
done:
  ret ptr %p
}
define ptr @__va_backdrop_new(ptr %parent, i64 %deadline) {
entry:
  %node = call ptr @__va_alloc_untracked(i64 4096)
  %isnull = icmp eq ptr %node, null
  br i1 %isnull, label %oom, label %init
oom:
  call void @__va_color_label(ptr @__va_str_oom, i64 19, i64 32)
  call void @__va_write(ptr @__va_str_newline, i64 1)
  call void @__va_exit(i32 101)
  br label %done
init:
  store i64 0, ptr %node
  %pp = getelementptr i8, ptr %node, i64 8
  store ptr %parent, ptr %pp
  %dp = getelementptr i8, ptr %node, i64 16
  store i64 %deadline, ptr %dp
  br label %done
done:
  %result = phi ptr [null, %oom], [%node, %init]
  ret ptr %result
}
define void @__va_backdrop_cancel(ptr %node) {
entry:
  %isnull = icmp eq ptr %node, null
  br i1 %isnull, label %done, label %set
set:
  store atomic i64 1, ptr %node release, align 8
  br label %done
done:
  ret void
}
@__va_str_oom = private unnamed_addr constant [34 x i8] c"thread 0 panicked: out of memory\0A\00"
define void @__va_backdrop_close(ptr %node) {
entry:
  %isnull = icmp eq ptr %node, null
  br i1 %isnull, label %done, label %set
set:
  store atomic i64 2, ptr %node release, align 8
  br label %done
done:
  ret void
}
define i32 @__va_backdrop_done_kind(ptr %node) {
entry:
  %now = call i64 @__va_now_ns()
  br label %loop
loop:
  %cur = phi ptr [%node, %entry], [%parent, %next]
  %isnull = icmp eq ptr %cur, null
  br i1 %isnull, label %none, label %check
check:
  %state = load atomic i64, ptr %cur acquire, align 8
  %cancelled = icmp ne i64 %state, 0
  br i1 %cancelled, label %canceled, label %deadline
deadline:
  %dp = getelementptr i8, ptr %cur, i64 16
  %dl = load i64, ptr %dp
  %hasdl = icmp ne i64 %dl, 0
  %past = icmp sge i64 %now, %dl
  %expired = and i1 %hasdl, %past
  br i1 %expired, label %expiredlabel, label %next
next:
  %pp = getelementptr i8, ptr %cur, i64 8
  %parent = load ptr, ptr %pp
  br label %loop
none:
  ret i32 0
canceled:
  ret i32 1
expiredlabel:
  ret i32 2
}
define i1 @__va_backdrop_is_done(ptr %node) {
entry:
  %now = call i64 @__va_now_ns()
  br label %loop
loop:
  %cur = phi ptr [%node, %entry], [%parent, %next]
  %isnull = icmp eq ptr %cur, null
  br i1 %isnull, label %no, label %check
check:
  %state = load atomic i64, ptr %cur acquire, align 8
  %cancelled = icmp ne i64 %state, 0
  br i1 %cancelled, label %yes, label %deadline
deadline:
  %dp = getelementptr i8, ptr %cur, i64 16
  %dl = load i64, ptr %dp
  %hasdl = icmp ne i64 %dl, 0
  %past = icmp sge i64 %now, %dl
  %expired = and i1 %hasdl, %past
  br i1 %expired, label %yes, label %next
next:
  %pp = getelementptr i8, ptr %cur, i64 8
  %parent = load ptr, ptr %pp
  br label %loop
yes:
  ret i1 1
no:
  ret i1 0
}
|};
      (if t.arch = Target.X86_64 && t.os = Target.Linux then
         {|
define i64 @__va_now_ns() {
entry:
  %ts = alloca { i64, i64 }
  %r = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},~{rcx},~{r11},~{memory}"(i64 228, i64 1, ptr %ts)
  %sec = load i64, ptr %ts
  %nsecp = getelementptr { i64, i64 }, ptr %ts, i32 0, i32 1
  %nsec = load i64, ptr %nsecp
  %secns = mul i64 %sec, 1000000000
  %total = add i64 %secns, %nsec
  ret i64 %total
}
|}
       else if t.arch = Target.Aarch64 && t.os = Target.Linux then
         {|
define i64 @__va_now_ns() {
entry:
  %ts = alloca { i64, i64 }
  %r = call i64 asm sideeffect "svc #0", "={x0},{x8},{x0},{x1},~{memory}"(i64 113, i64 1, ptr %ts)
  %sec = load i64, ptr %ts
  %nsecp = getelementptr { i64, i64 }, ptr %ts, i32 0, i32 1
  %nsec = load i64, ptr %nsecp
  %secns = mul i64 %sec, 1000000000
  %total = add i64 %secns, %nsec
  ret i64 %total
}
|}
       else "define i64 @__va_now_ns() {\nentry:\n  ret i64 0\n}\n");
      Printf.sprintf
        "@__va_scope_depth = internal %sglobal i32 0\n\
         @__va_scope_head = internal %sglobal ptr null\n\
         @__va_scope_bd = internal %sglobal ptr null\n\
         @__va_detached_live = internal global i32 0\n\
         @__va_detached_states = internal global ptr null\n\
         @__va_detached_lock = internal global i32 0\n\
         @__va_scope_saved = internal %sglobal [64 x ptr] zeroinitializer\n"
        tls tls tls tls;
      {|
define void @__va_detached_lock_acquire() {
entry:
  br label %loop
loop:
  %old = atomicrmw xchg ptr @__va_detached_lock, i32 1 acquire, align 4
  %got = icmp eq i32 %old, 0
  br i1 %got, label %out, label %spin
spin:
  call void @__va_spin_hint()
  br label %loop
out:
  ret void
}
define void @__va_detached_lock_release() {
entry:
  store atomic i32 0, ptr @__va_detached_lock release, align 4
  ret void
}
define void @__va_wait_thread_exit(ptr %state) {
entry:
  %tidp = getelementptr i8, ptr %state, i64 61464
  br label %loop
loop:
  %tid = load atomic i32, ptr %tidp acquire, align 4
  %gone = icmp eq i32 %tid, 0
  br i1 %gone, label %out, label %wait
wait:
  call void @__va_futex_wait(ptr %tidp, i32 %tid)
  br label %loop
out:
  ret void
}
define void @__va_reap_detached() {
entry:
  call void @__va_detached_lock_acquire()
  %head = load ptr, ptr @__va_detached_states
  br label %loop
loop:
  %cur = phi ptr [%head, %entry], [%next, %keep], [%next2, %dofree]
  %prev = phi ptr [null, %entry], [%cur, %keep], [%prev, %dofree]
  %isnull = icmp eq ptr %cur, null
  br i1 %isnull, label %done, label %check
check:
  %tidp = getelementptr i8, ptr %cur, i64 61464
  %tid = load atomic i32, ptr %tidp acquire, align 4
  %gone = icmp eq i32 %tid, 0
  br i1 %gone, label %free, label %keep
keep:
  %nextp = getelementptr i8, ptr %cur, i64 40
  %next = load ptr, ptr %nextp
  br label %loop
free:
  %nextp2 = getelementptr i8, ptr %cur, i64 40
  %next2 = load ptr, ptr %nextp2
  %prevnull = icmp eq ptr %prev, null
  br i1 %prevnull, label %headcase, label %linkcase
headcase:
  store ptr %next2, ptr @__va_detached_states
  br label %dofree
linkcase:
  %pp = getelementptr i8, ptr %prev, i64 40
  store ptr %next2, ptr %pp
  br label %dofree
dofree:
  call void @__va_free_untracked(ptr %cur, i64 65536)
  br label %loop
done:
  call void @__va_detached_lock_release()
  ret void
}
define void @__va_scope_enter() {
entry:
  %depth0 = load i32, ptr @__va_scope_depth
  %toodeep = icmp sge i32 %depth0, 64
  br i1 %toodeep, label %overflow, label %ok
overflow:
  call void @__va_exit(i32 101)
  br label %ok
ok:
  %depth = load i32, ptr @__va_scope_depth
  %depth64 = sext i32 %depth to i64
  %slot = getelementptr [64 x ptr], ptr @__va_scope_saved, i64 0, i64 %depth64
  %head = load ptr, ptr @__va_scope_head
  store ptr %head, ptr %slot
  %next = add i32 %depth, 1
  store i32 %next, ptr @__va_scope_depth
  ret void
}
define void @__va_scope_register(ptr %state) {
entry:
  %depth = load i32, ptr @__va_scope_depth
  %active = icmp sgt i32 %depth, 0
  br i1 %active, label %reg, label %done
reg:
  %head = load ptr, ptr @__va_scope_head
  %nextp = getelementptr i8, ptr %state, i64 40
  store ptr %head, ptr %nextp
  %regp = getelementptr i8, ptr %state, i64 48
  store i32 1, ptr %regp
  store ptr %state, ptr @__va_scope_head
  br label %done
done:
  ret void
}
define i1 @__va_scope_registered(ptr %state) {
entry:
  %regp = getelementptr i8, ptr %state, i64 48
  %reg = load i32, ptr %regp
  %isreg = icmp ne i32 %reg, 0
  ret i1 %isreg
}
define void @__va_scope_unregister(ptr %state) {
entry:
  %regp = getelementptr i8, ptr %state, i64 48
  store i32 0, ptr %regp
  %head = load ptr, ptr @__va_scope_head
  br label %loop
loop:
  %cur = phi ptr [%head, %entry], [%next, %step]
  %prev = phi ptr [null, %entry], [%cur, %step]
  %isnull = icmp eq ptr %cur, null
  br i1 %isnull, label %done, label %check
check:
  %match = icmp eq ptr %cur, %state
  br i1 %match, label %remove, label %step
step:
  %nextp = getelementptr i8, ptr %cur, i64 40
  %next = load ptr, ptr %nextp
  br label %loop
remove:
  %rnextp = getelementptr i8, ptr %cur, i64 40
  %rnext = load ptr, ptr %rnextp
  %prevnull = icmp eq ptr %prev, null
  br i1 %prevnull, label %headcase, label %linkcase
headcase:
  store ptr %rnext, ptr @__va_scope_head
  br label %done
linkcase:
  %pp = getelementptr i8, ptr %prev, i64 40
  store ptr %rnext, ptr %pp
  br label %done
done:
  ret void
}
define void @__va_wait_detached() {
entry:
  br label %loop
loop:
  %live = load atomic i32, ptr @__va_detached_live acquire, align 4
  %any = icmp sgt i32 %live, 0
  br i1 %any, label %wait, label %reap
wait:
  call void @__va_futex_wait_timeout(ptr @__va_detached_live, i32 %live, i64 10000000)
  br label %loop
reap:
  call void @__va_reap_detached()
  %head = load ptr, ptr @__va_detached_states
  %empty = icmp eq ptr %head, null
  br i1 %empty, label %done, label %reapwait
reapwait:
  %tidp = getelementptr i8, ptr %head, i64 61464
  %tid = load atomic i32, ptr %tidp acquire, align 4
  call void @__va_futex_wait_timeout(ptr %tidp, i32 %tid, i64 10000000)
  br label %reap
done:
  ret void
}
define void @__va_scope_set_bd(ptr %bd) {
entry:
  store ptr %bd, ptr @__va_scope_bd
  ret void
}
define void @__va_scope_cancel_current() {
entry:
  %bd = load ptr, ptr @__va_scope_bd
  call void @__va_backdrop_cancel(ptr %bd)
  ret void
}
define i1 @__va_scope_active() {
entry:
  %depth = load i32, ptr @__va_scope_depth
  %active = icmp sgt i32 %depth, 0
  ret i1 %active
}
define void @__va_scope_exit(ptr %bd) {
entry:
  %depth = load i32, ptr @__va_scope_depth
  %prev = sub i32 %depth, 1
  store i32 %prev, ptr @__va_scope_depth
  %prev64 = sext i32 %prev to i64
  %slot = getelementptr [64 x ptr], ptr @__va_scope_saved, i64 0, i64 %prev64
  %saved = load ptr, ptr %slot
  %head = load ptr, ptr @__va_scope_head
  store ptr %saved, ptr @__va_scope_head
  br label %prescan
prescan:
  %scan = phi ptr [%head, %entry], [%scannext, %scancont]
  %scanstop = icmp eq ptr %scan, %saved
  br i1 %scanstop, label %loop, label %scanbody
scanbody:
  %scandonep = getelementptr i8, ptr %scan, i64 4
  %scandone = load i32, ptr %scandonep
  %isdone = icmp ne i32 %scandone, 0
  %scanpanic = load i32, ptr %scan
  %ispanic0 = icmp ne i32 %scanpanic, 0
  %childpanicked = and i1 %isdone, %ispanic0
  br i1 %childpanicked, label %scancancel, label %scancont
scancancel:
  call void @__va_backdrop_cancel(ptr %bd)
  br label %scancont
scancont:
  %scannextp = getelementptr i8, ptr %scan, i64 40
  %scannext = load ptr, ptr %scannextp
  br label %prescan
loop:
  %cur = phi ptr [%head, %prescan], [%next, %cont]
  %panicked = phi ptr [null, %prescan], [%panicked2, %cont]
  %stop = icmp eq ptr %cur, %saved
  br i1 %stop, label %finish, label %join
join:
  %nextp = getelementptr i8, ptr %cur, i64 40
  %next = load ptr, ptr %nextp
  %donep = getelementptr i8, ptr %cur, i64 4
  br label %pollwait
pollwait:
  %curdone = load i32, ptr %donep
  %iscurdone = icmp ne i32 %curdone, 0
  br i1 %iscurdone, label %joined, label %pollsleep
pollsleep:
  call void @__va_futex_wait_timeout(ptr %donep, i32 0, i64 2000000)
  br label %pollscan
pollscan:
  %pscan = phi ptr [%head, %pollsleep], [%pscannext, %pollcont]
  %pstop = icmp eq ptr %pscan, %saved
  br i1 %pstop, label %pollwait, label %pollbody
pollbody:
  %pdonep = getelementptr i8, ptr %pscan, i64 4
  %pdone = load i32, ptr %pdonep
  %pisdone = icmp ne i32 %pdone, 0
  %ppanic = load i32, ptr %pscan
  %pispanic = icmp ne i32 %ppanic, 0
  %pchildpanicked = and i1 %pisdone, %pispanic
  br i1 %pchildpanicked, label %pollcancel, label %pollcont
pollcancel:
  call void @__va_backdrop_cancel(ptr %bd)
  br label %pollcont
pollcont:
  %pscannextp = getelementptr i8, ptr %pscan, i64 40
  %pscannext = load ptr, ptr %pscannextp
  br label %pollscan
joined:
  call void @__va_wait_thread_exit(ptr %cur)
  call void @__va_tsan_join(ptr %cur)
  %panic = load i32, ptr %cur
  %ispanic = icmp ne i32 %panic, 0
  %first = icmp eq ptr %panicked, null
  %record = and i1 %ispanic, %first
  %panicked2 = select i1 %record, ptr %cur, ptr %panicked
  br i1 %ispanic, label %siblingcancel, label %free
siblingcancel:
  call void @__va_backdrop_cancel(ptr %bd)
  br label %free
free:
  %stackp = getelementptr i8, ptr %cur, i64 32
  %stack = load ptr, ptr %stackp
  call void @__va_free_untracked(ptr %stack, i64 1052672)
  %tlsp = getelementptr i8, ptr %cur, i64 24
  %tls = load ptr, ptr %tlsp
  call void @__va_free_untracked(ptr %tls, i64 131072)
  %altp = getelementptr i8, ptr %cur, i64 56
  %alt = load ptr, ptr %altp
  %hasalt = icmp ne ptr %alt, null
  br i1 %hasalt, label %freealt, label %freestate
freealt:
  call void @__va_free_untracked(ptr %alt, i64 8192)
  br label %freestate
freestate:
  %keep = icmp eq ptr %cur, %panicked2
  br i1 %keep, label %cont, label %dofree
dofree:
  call void @__va_free_untracked(ptr %cur, i64 65536)
  br label %cont
cont:
  br label %loop
finish:
  %anypanic = icmp ne ptr %panicked, null
  br i1 %anypanic, label %report, label %done
report:
  call void @__va_panic_print_state(ptr %panicked)
  call void @__va_exit(i32 101)
  br label %done
done:
  ret void
}
|};
    ]
