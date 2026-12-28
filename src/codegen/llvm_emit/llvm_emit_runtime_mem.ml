open Va_base
open Va_mir

let weak_mem_fns =
  {|
define weak ptr @memcpy(ptr %dst, ptr %src, i64 %n) {
entry:
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%next, %body]
  %done = icmp uge i64 %i, %n
  br i1 %done, label %done_exit, label %body
body:
  %sp = getelementptr i8, ptr %src, i64 %i
  %c = load i8, ptr %sp
  %dp = getelementptr i8, ptr %dst, i64 %i
  store i8 %c, ptr %dp
  %next = add i64 %i, 1
  br label %loop
done_exit:
  ret ptr %dst
}

define weak ptr @memmove(ptr %dst, ptr %src, i64 %n) {
entry:
  %fwd = icmp ule ptr %dst, %src
  br i1 %fwd, label %forward, label %backward
forward:
  %r = call ptr @memcpy(ptr %dst, ptr %src, i64 %n)
  ret ptr %r
backward:
  br label %loop
loop:
  %i = phi i64 [%n, %backward], [%next, %body]
  %done = icmp eq i64 %i, 0
  br i1 %done, label %done_exit, label %body
body:
  %next = sub i64 %i, 1
  %sp = getelementptr i8, ptr %src, i64 %next
  %c = load i8, ptr %sp
  %dp = getelementptr i8, ptr %dst, i64 %next
  store i8 %c, ptr %dp
  br label %loop
done_exit:
  ret ptr %dst
}

define weak ptr @memset(ptr %dst, i32 %v, i64 %n) {
entry:
  %byte = trunc i32 %v to i8
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%next, %body]
  %done = icmp uge i64 %i, %n
  br i1 %done, label %done_exit, label %body
body:
  %dp = getelementptr i8, ptr %dst, i64 %i
  store i8 %byte, ptr %dp
  %next = add i64 %i, 1
  br label %loop
done_exit:
  ret ptr %dst
}

define weak i32 @memcmp(ptr %a, ptr %b, i64 %n) {
entry:
  %r = call i32 @__va_memcmp(ptr %a, ptr %b, i64 %n)
  ret i32 %r
}
|}

(* Stack-overflow guard (x86_64 Linux): SIGSEGV on an alternate stack
   prints a panic-style message and exits 101 instead of a raw segfault. *)
let stack_guard_fns (t : Target.t) =
  match (t.arch, t.os) with
  | Target.X86_64, Target.Linux ->
      {|
@__va_altstack = internal global [8192 x i8] zeroinitializer
@__va_str_stack_overflow = private unnamed_addr constant [34 x i8] c"thread 0 panicked: stack overflow\0A"

define internal void @__va_segv_handler(i32 %sig) noreturn {
entry:
  call void @__va_write(ptr @__va_str_stack_overflow, i64 34)
  call void @__va_exit(i32 101)
  ret void
}

define internal void @__va_sig_restorer() naked {
entry:
  call void asm sideeffect "mov $$15, %rax\0A\09syscall", "~{rax},~{memory}"()
  ret void
}

define void @__va_install_stack_guard() {
entry:
  %stack = alloca { ptr, i32, i64 }
  %sp = getelementptr { ptr, i32, i64 }, ptr %stack, i32 0, i32 0
  store ptr @__va_altstack, ptr %sp
  %sf = getelementptr { ptr, i32, i64 }, ptr %stack, i32 0, i32 1
  store i32 0, ptr %sf
  %ss = getelementptr { ptr, i32, i64 }, ptr %stack, i32 0, i32 2
  store i64 8192, ptr %ss
  %r1 = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},{rdx},~{rcx},~{r11},~{memory}"(i64 131, ptr %stack, ptr null, i64 0)
  %act = alloca { ptr, i64, ptr, i64, i64 }
  %ah = getelementptr { ptr, i64, ptr, i64, i64 }, ptr %act, i32 0, i32 0
  store ptr @__va_segv_handler, ptr %ah
  %afl = getelementptr { ptr, i64, ptr, i64, i64 }, ptr %act, i32 0, i32 1
  store i64 201326592, ptr %afl
  %ar = getelementptr { ptr, i64, ptr, i64, i64 }, ptr %act, i32 0, i32 2
  store ptr @__va_sig_restorer, ptr %ar
  %am = getelementptr { ptr, i64, ptr, i64, i64 }, ptr %act, i32 0, i32 3
  store i64 0, ptr %am
  %am2 = getelementptr { ptr, i64, ptr, i64, i64 }, ptr %act, i32 0, i32 4
  store i64 0, ptr %am2
  %r2 = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},{rdx},{r10},~{rcx},~{r11},~{memory}"(i64 13, i64 11, ptr %act, ptr null, i64 8)
  ret void
}
|}
  | _ -> "define void @__va_install_stack_guard() {\nentry:\n  ret void\n}\n"

let alloc_fns (t : Target.t) =
  match (t.arch, t.os) with
  | Target.X86_64, Target.Linux ->
      {|
define ptr @__va_alloc(i64 %size) {
entry:
  %r = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},{rdx},{r10},{r8},{r9},~{rcx},~{r11},~{memory}"(i64 9, i64 0, i64 %size, i64 3, i64 34, i64 -1, i64 0)
  %p = inttoptr i64 %r to ptr
  ret ptr %p
}
define void @__va_free(ptr %p, i64 %size) {
entry:
  %addr = ptrtoint ptr %p to i64
  %r = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},~{rcx},~{r11},~{memory}"(i64 11, i64 %addr, i64 %size)
  ret void
}
|}
  | Target.Aarch64, Target.Linux ->
      {|
define ptr @__va_alloc(i64 %size) {
entry:
  %r = call i64 asm sideeffect "svc #0", "={x0},{x8},{x0},{x1},{x2},{x3},{x4},{x5},~{memory}"(i64 222, i64 0, i64 %size, i64 3, i64 34, i64 -1, i64 0)
  %p = inttoptr i64 %r to ptr
  ret ptr %p
}
define void @__va_free(ptr %p, i64 %size) {
entry:
  %addr = ptrtoint ptr %p to i64
  %r = call i64 asm sideeffect "svc #0", "={x0},{x8},{x0},{x1},~{memory}"(i64 215, i64 %addr, i64 %size)
  ret void
}
|}
  | _ ->
      "define ptr @__va_alloc(i64 %size) {\n\
       entry:\n\
      \  ret ptr null\n\
       }\n\
       define void @__va_free(ptr %p, i64 %size) {\n\
       entry:\n\
      \  ret void\n\
       }\n"
