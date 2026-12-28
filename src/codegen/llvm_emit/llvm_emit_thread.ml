open Va_base

(* Real 1:1 OS threads on Linux x86_64 via clone(2), no libc/pthread
   (D-CON-1, D-SYS-3). State block layout (8192 bytes, mmap):
   0 panic i32, 4 done i32 (futex word), 8 detached i32, 12 lock i32,
   16 stack ptr, 24 tls ptr, 64 result, 1024 args, 2048 closure fn,
   2056 closure env. Stack 1 MiB, TLS area 128 KiB with FS at +64 KiB so
   thread_local(localexec) panic/errno slots and libc TLS offsets both
   land inside zeroed memory. Other targets: clone returns -1 and spawn
   surfaces a panic-tagged handle instead of running synchronously. *)

let is_linux_x86_64 (t : Target.t) =
  t.arch = Target.X86_64 && t.os = Target.Linux

let errno_symbol (t : Target.t) =
  match t.os with
  | Target.Macos | Target.Freebsd -> Some "__error"
  | Target.Linux -> Some "__errno_location"
  | Target.Windows | Target.Freestanding -> None

let emit (t : Target.t) =
  let tls = if is_linux_x86_64 t then "thread_local(localexec) " else "" in
  let errno_fns =
    match errno_symbol t with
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
  let thread_fns =
    if is_linux_x86_64 t then
      {|
define i64 @__va_clone(ptr %stack) {
entry:
  %tid = call i64 asm sideeffect "mov $$56, %eax\0A\09mov $$331520, %edi\0A\09xor %edx, %edx\0A\09xor %r10d, %r10d\0A\09xor %r8d, %r8d\0A\09syscall\0A\09test %rax, %rax\0A\09jnz 2f\0A\09mov 16(%rsp), %rsi\0A\09mov $$4098, %edi\0A\09mov $$158, %eax\0A\09syscall\0A\09mov %rsi, %fs:0\0A\09pop %rax\0A\09pop %rdi\0A\09mov %rdi, %rbx\0A\09mov 8(%rsp), %r12\0A\09mov 16(%rsp), %r13\0A\09add $$24, %rsp\0A\09call *%rax\0A\09mov %eax, %r14d\0A\09test %eax, %eax\0A\09je 3f\0A\09mov $$11, %eax\0A\09mov %r12, %rdi\0A\09mov $$1052672, %esi\0A\09syscall\0A\09mov $$11, %eax\0A\09mov %r13, %rdi\0A\09mov $$131072, %esi\0A\09syscall\0A\09mov $$11, %eax\0A\09mov %rbx, %rdi\0A\09mov $$8192, %esi\0A\09syscall\0A\09cmp $$2, %r14d\0A\09je 4f\0A\09xor %edi, %edi\0A\09jmp 5f\0A\094:\0A\09mov $$101, %edi\0A\095:\0A\09mov $$231, %eax\0A\09syscall\0A\09ud2\0A\093:\0A\09xor %edi, %edi\0A\09mov $$60, %eax\0A\09syscall\0A\09ud2\0A\092:", "={rax},{rsi},~{rdi},~{rdx},~{r8},~{r10},~{rcx},~{r11},~{rbx},~{r12},~{r13},~{r14},~{memory},~{flags}"(ptr %stack)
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
  %r = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},{rdx},{r10},~{rcx},~{r11},~{memory}"(i64 202, i64 %a, i64 0, i64 0, i64 0)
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
|}
  in
  String.concat ""
    [
      Printf.sprintf "@__va_captured_errno = internal %sglobal i32 0\n" tls;
      (if is_linux_x86_64 t then
         "@__va_tls_main = internal global [131072 x i8] zeroinitializer\n"
       else "");
      errno_fns;
      "define i32 @__va_captured_errno_value() {\n\
       entry:\n\
      \  %v = load i32, ptr @__va_captured_errno\n\
      \  ret i32 %v\n\
       }\n";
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
define i32 @__va_thread_finish(ptr %state) {
entry:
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
  %ispanic = icmp ne i32 %panic, 0
  br i1 %ispanic, label %print, label %clean
print:
  call void @__va_panic_print()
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
define ptr @__va_backdrop_new(ptr %parent, i64 %deadline) {
entry:
  %node = call ptr @__va_alloc(i64 4096)
  %isnull = icmp eq ptr %node, null
  br i1 %isnull, label %done, label %init
init:
  store i64 0, ptr %node
  %pp = getelementptr i8, ptr %node, i64 8
  store ptr %parent, ptr %pp
  %dp = getelementptr i8, ptr %node, i64 16
  store i64 %deadline, ptr %dp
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
  store atomic i64 1, ptr %node release, align 8
  br label %done
done:
  ret void
}
define i1 @__va_backdrop_is_done(ptr %node) {
entry:
  br label %loop
loop:
  %cur = phi ptr [%node, %entry], [%parent, %next]
  %isnull = icmp eq ptr %cur, null
  br i1 %isnull, label %no, label %check
check:
  %state = load atomic i64, ptr %cur acquire, align 8
  %cancelled = icmp ne i64 %state, 0
  br i1 %cancelled, label %yes, label %next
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
      {|
@__va_scope_depth = internal global i32 0
@__va_scope_head = internal global ptr null
@__va_scope_saved = internal global [64 x ptr] zeroinitializer
define void @__va_scope_enter() {
entry:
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
  store ptr %state, ptr @__va_scope_head
  br label %done
done:
  ret void
}
define void @__va_scope_unregister(ptr %state) {
entry:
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
define i1 @__va_scope_active() {
entry:
  %depth = load i32, ptr @__va_scope_depth
  %active = icmp sgt i32 %depth, 0
  ret i1 %active
}
define void @__va_scope_exit() {
entry:
  %depth = load i32, ptr @__va_scope_depth
  %prev = sub i32 %depth, 1
  store i32 %prev, ptr @__va_scope_depth
  %prev64 = sext i32 %prev to i64
  %slot = getelementptr [64 x ptr], ptr @__va_scope_saved, i64 0, i64 %prev64
  %saved = load ptr, ptr %slot
  %head = load ptr, ptr @__va_scope_head
  store ptr %saved, ptr @__va_scope_head
  br label %loop
loop:
  %cur = phi ptr [%head, %entry], [%next, %free]
  %stop = icmp eq ptr %cur, %saved
  br i1 %stop, label %done, label %join
join:
  %nextp = getelementptr i8, ptr %cur, i64 40
  %next = load ptr, ptr %nextp
  %donep = getelementptr i8, ptr %cur, i64 4
  call void @__va_futex_wait(ptr %donep, i32 0)
  %panic = load i32, ptr %cur
  %ispanic = icmp ne i32 %panic, 0
  br i1 %ispanic, label %panicexit, label %free
panicexit:
  call void @__va_exit(i32 101)
  br label %free
free:
  %stackp = getelementptr i8, ptr %cur, i64 32
  %stack = load ptr, ptr %stackp
  call void @__va_free(ptr %stack, i64 1052672)
  %tlsp = getelementptr i8, ptr %cur, i64 24
  %tls = load ptr, ptr %tlsp
  call void @__va_free(ptr %tls, i64 131072)
  call void @__va_free(ptr %cur, i64 8192)
  br label %loop
done:
  ret void
}
|};
    ]
