open Va_base
open Va_mir

(* nobuiltin on every routine: without it LLVM loop-idiom recognition
   may rewrite the byte loop into a call to the very function being
   defined, recursing forever at higher optimize levels. *)
let weak_mem_fns =
  {|
define weak ptr @memcpy(ptr %dst, ptr %src, i64 %n) nobuiltin {
entry:
  br label %wloop
wloop:
  %i = phi i64 [0, %entry], [%wnext, %wbody]
  %wrem = sub i64 %n, %i
  %wdone = icmp ult i64 %wrem, 8
  br i1 %wdone, label %bloop, label %wbody
wbody:
  %wsp = getelementptr i8, ptr %src, i64 %i
  %w = load i64, ptr %wsp, align 1
  %wdp = getelementptr i8, ptr %dst, i64 %i
  store i64 %w, ptr %wdp, align 1
  %wnext = add i64 %i, 8
  br label %wloop
bloop:
  %j = phi i64 [%i, %wloop], [%bnext, %bbody]
  %bdone = icmp uge i64 %j, %n
  br i1 %bdone, label %done_exit, label %bbody
bbody:
  %sp = getelementptr i8, ptr %src, i64 %j
  %c = load i8, ptr %sp
  %dp = getelementptr i8, ptr %dst, i64 %j
  store i8 %c, ptr %dp
  %bnext = add i64 %j, 1
  br label %bloop
done_exit:
  ret ptr %dst
}

define weak ptr @memmove(ptr %dst, ptr %src, i64 %n) nobuiltin {
entry:
  %fwd = icmp ule ptr %dst, %src
  br i1 %fwd, label %forward, label %bwloop
forward:
  %r = call ptr @memcpy(ptr %dst, ptr %src, i64 %n)
  ret ptr %r
bwloop:
  %i = phi i64 [%n, %entry], [%wprev, %bwbody]
  %wdone = icmp ult i64 %i, 8
  br i1 %wdone, label %bbloop, label %bwbody
bwbody:
  %wprev = sub i64 %i, 8
  %wsp = getelementptr i8, ptr %src, i64 %wprev
  %w = load i64, ptr %wsp, align 1
  %wdp = getelementptr i8, ptr %dst, i64 %wprev
  store i64 %w, ptr %wdp, align 1
  br label %bwloop
bbloop:
  %j = phi i64 [%i, %bwloop], [%bprev, %bbbody]
  %bdone = icmp eq i64 %j, 0
  br i1 %bdone, label %done_exit, label %bbbody
bbbody:
  %bprev = sub i64 %j, 1
  %sp = getelementptr i8, ptr %src, i64 %bprev
  %c = load i8, ptr %sp
  %dp = getelementptr i8, ptr %dst, i64 %bprev
  store i8 %c, ptr %dp
  br label %bbloop
done_exit:
  ret ptr %dst
}

define weak ptr @memset(ptr %dst, i32 %v, i64 %n) nobuiltin {
entry:
  %byte = trunc i32 %v to i8
  %b64 = zext i8 %byte to i64
  %pattern = mul i64 %b64, 72340172838076673
  br label %wloop
wloop:
  %i = phi i64 [0, %entry], [%wnext, %wbody]
  %wrem = sub i64 %n, %i
  %wdone = icmp ult i64 %wrem, 8
  br i1 %wdone, label %bloop, label %wbody
wbody:
  %wdp = getelementptr i8, ptr %dst, i64 %i
  store i64 %pattern, ptr %wdp, align 1
  %wnext = add i64 %i, 8
  br label %wloop
bloop:
  %j = phi i64 [%i, %wloop], [%bnext, %bbody]
  %bdone = icmp uge i64 %j, %n
  br i1 %bdone, label %done_exit, label %bbody
bbody:
  %dp = getelementptr i8, ptr %dst, i64 %j
  store i8 %byte, ptr %dp
  %bnext = add i64 %j, 1
  br label %bloop
done_exit:
  ret ptr %dst
}

define weak i32 @memcmp(ptr %a, ptr %b, i64 %n) nobuiltin {
entry:
  %r = call i32 @__va_memcmp(ptr %a, ptr %b, i64 %n)
  ret i32 %r
}
|}

(* The release optimizer's loop-idiom recognition may rewrite a byte
   loop into a call to a libc string routine. VA links no libc unless
   the target opts in, so provide weak definitions for every routine
   idiom recognition can name; on libc targets the real ones win.
   [no-builtins] stops each body being rewritten into a call to
   itself. *)
let weak_str_fns bits =
  let template =
    {|
define weak iBITS @strlen(ptr %p) nobuiltin "no-builtins" {
entry:
  br label %loop
loop:
  %i = phi iBITS [0, %entry], [%next, %body]
  %sp = getelementptr i8, ptr %p, iBITS %i
  %c = load i8, ptr %sp
  %done = icmp eq i8 %c, 0
  br i1 %done, label %exit, label %body
body:
  %next = add iBITS %i, 1
  br label %loop
exit:
  ret iBITS %i
}

define weak ptr @strcpy(ptr %dst, ptr %src) nobuiltin "no-builtins" {
entry:
  br label %loop
loop:
  %i = phi iBITS [0, %entry], [%next, %body]
  %sp = getelementptr i8, ptr %src, iBITS %i
  %c = load i8, ptr %sp
  %dp = getelementptr i8, ptr %dst, iBITS %i
  store i8 %c, ptr %dp
  %done = icmp eq i8 %c, 0
  br i1 %done, label %exit, label %body
body:
  %next = add iBITS %i, 1
  br label %loop
exit:
  ret ptr %dst
}

define weak ptr @strncpy(ptr %dst, ptr %src, iBITS %n) nobuiltin "no-builtins" {
entry:
  br label %loop
loop:
  %i = phi iBITS [0, %entry], [%next, %body]
  %full = icmp uge iBITS %i, %n
  br i1 %full, label %exit, label %check
check:
  %sp = getelementptr i8, ptr %src, iBITS %i
  %c = load i8, ptr %sp
  %dp = getelementptr i8, ptr %dst, iBITS %i
  store i8 %c, ptr %dp
  %done = icmp eq i8 %c, 0
  %next = add iBITS %i, 1
  br i1 %done, label %pad, label %body
pad:
  %j = phi iBITS [%next, %check], [%jnext, %padbody]
  %pfull = icmp uge iBITS %j, %n
  br i1 %pfull, label %exit, label %padbody
padbody:
  %pp = getelementptr i8, ptr %dst, iBITS %j
  store i8 0, ptr %pp
  %jnext = add iBITS %j, 1
  br label %pad
body:
  br label %loop
exit:
  ret ptr %dst
}

define weak ptr @strcat(ptr %dst, ptr %src) nobuiltin "no-builtins" {
entry:
  br label %scan
scan:
  %i = phi iBITS [0, %entry], [%inext, %scanbody]
  %sp = getelementptr i8, ptr %dst, iBITS %i
  %c = load i8, ptr %sp
  %done = icmp eq i8 %c, 0
  br i1 %done, label %copy, label %scanbody
scanbody:
  %inext = add iBITS %i, 1
  br label %scan
copy:
  %j = phi iBITS [0, %scan], [%jnext, %copybody]
  %scp = getelementptr i8, ptr %src, iBITS %j
  %sc = load i8, ptr %scp
  %off = add iBITS %i, %j
  %dp = getelementptr i8, ptr %dst, iBITS %off
  store i8 %sc, ptr %dp
  %sdone = icmp eq i8 %sc, 0
  br i1 %sdone, label %exit, label %copybody
copybody:
  %jnext = add iBITS %j, 1
  br label %copy
exit:
  ret ptr %dst
}

define weak i32 @strcmp(ptr %a, ptr %b) nobuiltin "no-builtins" {
entry:
  br label %loop
loop:
  %i = phi iBITS [0, %entry], [%next, %body]
  %ap = getelementptr i8, ptr %a, iBITS %i
  %ca = load i8, ptr %ap
  %bp = getelementptr i8, ptr %b, iBITS %i
  %cb = load i8, ptr %bp
  %diff = icmp ne i8 %ca, %cb
  %end = icmp eq i8 %ca, 0
  %stop = or i1 %diff, %end
  br i1 %stop, label %exit, label %body
body:
  %next = add iBITS %i, 1
  br label %loop
exit:
  %ua = zext i8 %ca to i32
  %ub = zext i8 %cb to i32
  %r = sub i32 %ua, %ub
  ret i32 %r
}

define weak ptr @memchr(ptr %p, i32 %v, iBITS %n) nobuiltin "no-builtins" {
entry:
  %byte = trunc i32 %v to i8
  br label %loop
loop:
  %i = phi iBITS [0, %entry], [%next, %body]
  %full = icmp uge iBITS %i, %n
  br i1 %full, label %miss, label %check
check:
  %sp = getelementptr i8, ptr %p, iBITS %i
  %c = load i8, ptr %sp
  %hit = icmp eq i8 %c, %byte
  br i1 %hit, label %found, label %body
body:
  %next = add iBITS %i, 1
  br label %loop
found:
  %r = getelementptr i8, ptr %p, iBITS %i
  ret ptr %r
miss:
  ret ptr null
}
|}
  in
  let out = Buffer.create (String.length template) in
  let rec go i =
    if i >= String.length template then Buffer.contents out
    else if i + 4 <= String.length template && String.sub template i 4 = "BITS"
    then (
      Buffer.add_string out (string_of_int bits);
      go (i + 4))
    else (
      Buffer.add_char out template.[i];
      go (i + 1))
  in
  go 0

(* Stack-overflow guard (x86_64 Linux): SIGSEGV on an alternate stack
   prints a panic-style message and exits 101 instead of a raw segfault. *)
let stack_guard_fns (t : Target.t) =
  match (t.arch, t.os) with
  | Target.X86_64, Target.Linux ->
      {|
@__va_altstack = internal global [8192 x i8] zeroinitializer
@__va_str_stack_overflow = private unnamed_addr constant [80 x i8] c"thread 0 panicked: segmentation fault (stack overflow or invalid memory access)\0A"

define internal void @__va_segv_handler(i32 %sig) noreturn {
entry:
  call void @__va_color_label(ptr @__va_str_stack_overflow, i64 19, i64 79)
  call void @__va_write(ptr @__va_str_newline, i64 1)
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

define void @__va_install_child_guard(ptr %alt) {
entry:
  %stack = alloca { ptr, i32, i64 }
  %sp = getelementptr { ptr, i32, i64 }, ptr %stack, i32 0, i32 0
  store ptr %alt, ptr %sp
  %sf = getelementptr { ptr, i32, i64 }, ptr %stack, i32 0, i32 1
  store i32 0, ptr %sf
  %ss = getelementptr { ptr, i32, i64 }, ptr %stack, i32 0, i32 2
  store i64 8192, ptr %ss
  %r1 = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},{rdx},~{rcx},~{r11},~{memory}"(i64 131, ptr %stack, ptr null, i64 0)
  ret void
}
|}
  | Target.Aarch64, Target.Linux ->
      {|
@__va_altstack = internal global [8192 x i8] zeroinitializer
@__va_str_stack_overflow = private unnamed_addr constant [80 x i8] c"thread 0 panicked: segmentation fault (stack overflow or invalid memory access)\0A"

define internal void @__va_segv_handler(i32 %sig) noreturn {
entry:
  call void @__va_color_label(ptr @__va_str_stack_overflow, i64 19, i64 79)
  call void @__va_write(ptr @__va_str_newline, i64 1)
  call void @__va_exit(i32 101)
  ret void
}

define internal void @__va_sig_restorer() naked {
entry:
  call void asm sideeffect "mov x8, #139\0A\09svc #0", "~{x8},~{memory}"()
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
  %r1 = call i64 asm sideeffect "svc #0", "={x0},{x8},{x0},{x1},~{memory}"(i64 132, ptr %stack, ptr null)
  %act = alloca { ptr, i64, ptr, i64 }
  %ah = getelementptr { ptr, i64, ptr, i64 }, ptr %act, i32 0, i32 0
  store ptr @__va_segv_handler, ptr %ah
  %afl = getelementptr { ptr, i64, ptr, i64 }, ptr %act, i32 0, i32 1
  store i64 201326592, ptr %afl
  %ar = getelementptr { ptr, i64, ptr, i64 }, ptr %act, i32 0, i32 2
  store ptr @__va_sig_restorer, ptr %ar
  %am = getelementptr { ptr, i64, ptr, i64 }, ptr %act, i32 0, i32 3
  store i64 0, ptr %am
  %r2 = call i64 asm sideeffect "svc #0", "={x0},{x8},{x0},{x1},{x2},{x3},~{memory}"(i64 134, i64 11, ptr %act, ptr null, i64 8)
  ret void
}

define void @__va_install_child_guard(ptr %alt) {
entry:
  %stack = alloca { ptr, i32, i64 }
  %sp = getelementptr { ptr, i32, i64 }, ptr %stack, i32 0, i32 0
  store ptr %alt, ptr %sp
  %sf = getelementptr { ptr, i32, i64 }, ptr %stack, i32 0, i32 1
  store i32 0, ptr %sf
  %ss = getelementptr { ptr, i32, i64 }, ptr %stack, i32 0, i32 2
  store i64 8192, ptr %ss
  %r1 = call i64 asm sideeffect "svc #0", "={x0},{x8},{x0},{x1},~{memory}"(i64 132, ptr %stack, ptr null)
  ret void
}
|}
  | _ ->
      "define void @__va_install_stack_guard() {\n\
       entry:\n\
      \  ret void\n\
       }\n\
       define void @__va_install_child_guard(ptr %alt) {\n\
       entry:\n\
      \  ret void\n\
       }\n"

let alloc_fns_raw (t : Target.t) =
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

(* Address/leak sanitizer allocator: header magic + size, 32-byte
   redzone after the user region, overwrite on free, live-allocation
   count for the leak check at exit. Catches heap overflow past the
   end (at free time), double free, invalid free, and leaks. *)
let sanitize_wrapper ~leak =
  let leak_check =
    if leak then
      {|
define void @__va_sanitize_leak_check() {
entry:
  call void @__va_wait_detached()
  %live = load i64, ptr @__va_san_live
  %any = icmp sgt i64 %live, 0
  br i1 %any, label %report, label %done
report:
  call void @__va_color_label(ptr @__va_san_msg_leak, i64 11, i64 52)
  call void @__va_write(ptr @__va_str_newline, i64 1)
  call void @__va_exit(i32 101)
  br label %done
done:
  ret void
}
|}
    else "define void @__va_sanitize_leak_check() {\nentry:\n  ret void\n}\n"
  in
  {|
@__va_san_live = internal global i64 0
@__va_san_bases = internal global [4096 x ptr] zeroinitializer
@__va_san_sizes = internal global [4096 x i64] zeroinitializer
@__va_san_lock = internal global i32 0
@__va_san_msg_access = private unnamed_addr constant [66 x i8] c"sanitizer: invalid memory access: outside a live heap allocation\0A\00"
define void @__va_san_lock_acquire() {
entry:
  br label %try
try:
  %old = atomicrmw xchg ptr @__va_san_lock, i32 1 acquire
  %got = icmp eq i32 %old, 0
  br i1 %got, label %done, label %try
done:
  ret void
}
define void @__va_san_lock_release() {
entry:
  store atomic i32 0, ptr @__va_san_lock release, align 4
  ret void
}
define void @__va_san_register(ptr %user, i64 %size) {
entry:
  call void @__va_san_lock_acquire()
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%next, %sannext]
  %more = icmp slt i64 %i, 4096
  br i1 %more, label %body, label %done
body:
  %bp = getelementptr [4096 x ptr], ptr @__va_san_bases, i64 0, i64 %i
  %cur = load ptr, ptr %bp
  %isnull = icmp eq ptr %cur, null
  %sp0 = getelementptr [4096 x i64], ptr @__va_san_sizes, i64 0, i64 %i
  %cursize = load i64, ptr %sp0
  %isfreed = icmp eq i64 %cursize, -1
  %free = or i1 %isnull, %isfreed
  br i1 %free, label %put, label %sannext
put:
  store ptr %user, ptr %bp
  %sp = getelementptr [4096 x i64], ptr @__va_san_sizes, i64 0, i64 %i
  store i64 %size, ptr %sp
  br label %done
sannext:
  %next = add i64 %i, 1
  br label %loop
done:
  call void @__va_san_lock_release()
  ret void
}
define void @__va_san_unregister(ptr %user) {
entry:
  call void @__va_san_lock_acquire()
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%next, %sannext]
  %more = icmp slt i64 %i, 4096
  br i1 %more, label %body, label %done
body:
  %bp = getelementptr [4096 x ptr], ptr @__va_san_bases, i64 0, i64 %i
  %cur = load ptr, ptr %bp
  %match = icmp eq ptr %cur, %user
  br i1 %match, label %clear, label %sannext
clear:
  %sp = getelementptr [4096 x i64], ptr @__va_san_sizes, i64 0, i64 %i
  store i64 -1, ptr %sp
  br label %done
sannext:
  %next = add i64 %i, 1
  br label %loop
done:
  call void @__va_san_lock_release()
  ret void
}
define void @__va_san_check(ptr %p, i64 %size) {
entry:
  %isnull = icmp eq ptr %p, null
  br i1 %isnull, label %bad, label %scaninit
scaninit:
  call void @__va_san_lock_acquire()
  %addr = ptrtoint ptr %p to i64
  br label %loop
loop:
  %i = phi i64 [0, %scaninit], [%next, %sannext]
  %more = icmp slt i64 %i, 4096
  br i1 %more, label %body, label %found
body:
  %bp = getelementptr [4096 x ptr], ptr @__va_san_bases, i64 0, i64 %i
  %base = load ptr, ptr %bp
  %has = icmp ne ptr %base, null
  br i1 %has, label %range, label %sannext
range:
  %baseaddr = ptrtoint ptr %base to i64
  %sp = getelementptr [4096 x i64], ptr @__va_san_sizes, i64 0, i64 %i
  %allocsize = load i64, ptr %sp
  %offset = sub i64 %addr, %baseaddr
  %live = icmp sge i64 %allocsize, 0
  %inside = icmp sge i64 %offset, 0
  %end = add i64 %offset, %size
  %fits = icmp sle i64 %end, %allocsize
  %ok0 = and i1 %inside, %fits
  %ok = and i1 %live, %ok0
  br i1 %ok, label %found, label %near
near:
  %nearlow = icmp sge i64 %offset, -64
  %span = select i1 %live, i64 %allocsize, i64 4096
  %nearhigh0 = add i64 %span, 64
  %nearhigh = icmp sle i64 %offset, %nearhigh0
  %isnear = and i1 %nearlow, %nearhigh
  br i1 %isnear, label %badnear, label %sannext
sannext:
  %next = add i64 %i, 1
  br label %loop
found:
  call void @__va_san_lock_release()
  ret void
badnear:
  call void @__va_san_lock_release()
  br label %bad
bad:
  call void @__va_color_label(ptr @__va_san_msg_access, i64 11, i64 64)
  call void @__va_write(ptr @__va_str_newline, i64 1)
  call void @__va_exit(i32 101)
  ret void
}
@__va_san_msg_leak = private unnamed_addr constant [54 x i8] c"sanitizer: memory leak: allocations were never freed\0A\00"
@__va_san_msg_badfree = private unnamed_addr constant [56 x i8] c"sanitizer: invalid or double free of a heap allocation\0A\00"
@__va_san_msg_overflow = private unnamed_addr constant [70 x i8] c"sanitizer: heap buffer overflow: wrote past the end of an allocation\0A\00"
define ptr @__va_alloc(i64 %size) {
entry:
  %total = add i64 %size, 64
  %raw = call ptr @__va_alloc_raw(i64 %total)
  %isnull = icmp eq ptr %raw, null
  br i1 %isnull, label %done, label %init
init:
  store i64 1447908946, ptr %raw
  %sizep = getelementptr i8, ptr %raw, i64 8
  store i64 %size, ptr %sizep
  %user = getelementptr i8, ptr %raw, i64 32
  %rz = getelementptr i8, ptr %user, i64 %size
  br label %rzloop
rzloop:
  %i = phi i64 [0, %init], [%next, %rzbody]
  %more = icmp slt i64 %i, 32
  br i1 %more, label %rzbody, label %count
rzbody:
  %rp = getelementptr i8, ptr %rz, i64 %i
  store i8 -6, ptr %rp
  %next = add i64 %i, 1
  br label %rzloop
count:
  call void @__va_san_register(ptr %user, i64 %size)
  %live = load i64, ptr @__va_san_live
  %live2 = add i64 %live, 1
  store i64 %live2, ptr @__va_san_live
  br label %done
done:
  %result = phi ptr [null, %entry], [%user, %count]
  ret ptr %result
}
define void @__va_free(ptr %p, i64 %size) {
entry:
  %isnull = icmp eq ptr %p, null
  br i1 %isnull, label %done, label %check
check:
  %raw = getelementptr i8, ptr %p, i64 -32
  %magic = load i64, ptr %raw
  %ok = icmp eq i64 %magic, 1447908946
  br i1 %ok, label %rzcheck, label %badfree
badfree:
  call void @__va_color_label(ptr @__va_san_msg_badfree, i64 11, i64 54)
  call void @__va_write(ptr @__va_str_newline, i64 1)
  call void @__va_exit(i32 101)
  br label %done
rzcheck:
  %sizep = getelementptr i8, ptr %raw, i64 8
  %stored = load i64, ptr %sizep
  %rz = getelementptr i8, ptr %p, i64 %stored
  br label %rzloop
rzloop:
  %i = phi i64 [0, %rzcheck], [%next, %rznext]
  %more = icmp slt i64 %i, 32
  br i1 %more, label %rzbody, label %overwrite
rzbody:
  %rp = getelementptr i8, ptr %rz, i64 %i
  %byte = load i8, ptr %rp
  %intact = icmp eq i8 %byte, -6
  br i1 %intact, label %rznext, label %overflow
rznext:
  %next = add i64 %i, 1
  br label %rzloop
overflow:
  call void @__va_color_label(ptr @__va_san_msg_overflow, i64 11, i64 68)
  call void @__va_write(ptr @__va_str_newline, i64 1)
  call void @__va_exit(i32 101)
  br label %done
overwrite:
  br label %ploop
ploop:
  %j = phi i64 [0, %overwrite], [%jnext, %pbody]
  %pmore = icmp slt i64 %j, %stored
  br i1 %pmore, label %pbody, label %release
pbody:
  %pp = getelementptr i8, ptr %p, i64 %j
  store i8 -35, ptr %pp
  %jnext = add i64 %j, 1
  br label %ploop
release:
  call void @__va_san_unregister(ptr %p)
  store i64 0, ptr %raw
  %live = load i64, ptr @__va_san_live
  %live2 = sub i64 %live, 1
  store i64 %live2, ptr @__va_san_live
  %total = add i64 %stored, 64
  call void @__va_free_raw(ptr %raw, i64 %total)
  br label %done
done:
  ret void
}
|}
  ^ leak_check

let mprotect_fn (t : Target.t) =
  match (t.arch, t.os) with
  | Target.X86_64, Target.Linux ->
      {|
define void @__va_mprotect_none(ptr %p, i64 %size) {
entry:
  %addr = ptrtoint ptr %p to i64
  %r = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},{rdx},~{rcx},~{r11},~{memory}"(i64 10, i64 %addr, i64 %size, i64 0)
  ret void
}
|}
  | Target.Aarch64, Target.Linux ->
      {|
define void @__va_mprotect_none(ptr %p, i64 %size) {
entry:
  %addr = ptrtoint ptr %p to i64
  %r = call i64 asm sideeffect "svc #0", "={x0},{x8},{x0},{x1},{x2},~{memory}"(i64 226, i64 %addr, i64 %size, i64 0)
  ret void
}
|}
  | _ ->
      "define void @__va_mprotect_none(ptr %p, i64 %size) {\n\
       entry:\n\
      \  ret void\n\
       }\n"

let alloc_fns ?(sanitize = []) (t : Target.t) =
  let raw = alloc_fns_raw t ^ mprotect_fn t in
  if List.mem "address" sanitize || List.mem "leak" sanitize then
    let replace_all text needle replacement =
      let n = String.length needle in
      let buf = Buffer.create (String.length text) in
      let rec go i =
        if i + n <= String.length text && String.sub text i n = needle then (
          Buffer.add_string buf replacement;
          go (i + n))
        else if i < String.length text then (
          Buffer.add_char buf text.[i];
          go (i + 1))
      in
      go 0;
      Buffer.contents buf
    in
    let renamed =
      replace_all
        (replace_all raw "@__va_alloc(" "@__va_alloc_raw(")
        "@__va_free(" "@__va_free_raw("
    in
    renamed
    ^ "define ptr @__va_alloc_untracked(i64 %size) {\n\
       entry:\n\
      \  %p = call ptr @__va_alloc_raw(i64 %size)\n\
      \  ret ptr %p\n\
       }\n\
       define void @__va_free_untracked(ptr %p, i64 %size) {\n\
       entry:\n\
      \  call void @__va_free_raw(ptr %p, i64 %size)\n\
      \  ret void\n\
       }\n"
    ^ sanitize_wrapper ~leak:(List.mem "leak" sanitize)
  else
    raw
    ^ "@__va_san_msg_null = private unnamed_addr constant [54 x i8] \
       c\"sanitizer: null pointer access is undefined behavior\\0A\\00\"\n\
       define void @__va_san_check(ptr %p, i64 %size) {\n\
       entry:\n\
      \  %isnull = icmp eq ptr %p, null\n\
      \  br i1 %isnull, label %bad, label %done\n\
       bad:\n\
      \  call void @__va_color_label(ptr @__va_san_msg_null, i64 11, i64 52)\n\
      \  call void @__va_write(ptr @__va_str_newline, i64 1)\n\
      \  call void @__va_exit(i32 101)\n\
      \  br label %done\n\
       done:\n\
      \  ret void\n\
       }\n"
    ^ "define ptr @__va_alloc_untracked(i64 %size) {\n\
       entry:\n\
      \  %p = call ptr @__va_alloc(i64 %size)\n\
      \  ret ptr %p\n\
       }\n\
       define void @__va_free_untracked(ptr %p, i64 %size) {\n\
       entry:\n\
      \  call void @__va_free(ptr %p, i64 %size)\n\
      \  ret void\n\
       }\n"
    ^ "define void @__va_sanitize_leak_check() {\nentry:\n  ret void\n}\n"
