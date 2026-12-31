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
define void @__va_futex_wake_all(ptr %addr) {
entry:
  %a = ptrtoint ptr %addr to i64
  %r = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},{rdx},~{rcx},~{r11},~{memory}"(i64 202, i64 %a, i64 1, i64 2147483647)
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
define void @__va_futex_wake_all(ptr %addr) {
entry:
  %a = ptrtoint ptr %addr to i64
  %r = call i64 asm sideeffect "svc #0", "={x0},{x8},{x0},{x1},{x2},~{memory}"(i64 98, i64 %a, i64 1, i64 2147483647)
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
define void @__va_futex_wake_all(ptr %addr) {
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
  let rename_clone_to suffix text =
    let needle = "define i64 @__va_clone(ptr %stack)" in
    let n = String.length needle and m = String.length text in
    let rec find_last i acc =
      if i + n > m then acc
      else
        find_last (i + 1) (if String.sub text i n = needle then Some i else acc)
    in
    match find_last 0 None with
    | Some i ->
        String.sub text 0 i ^ "define i64 @__va_clone_" ^ suffix
        ^ "(ptr %stack)"
        ^ String.sub text (i + n) (m - i - n)
    | None -> text
  in
  let rename_clone text = rename_clone_to "raw" text in
  let thread_fns =
    if Target.uses_libc t && t.os = Target.Linux then
      rename_clone thread_fns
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
  (* Debug builds only: VA_SPAWN_FAIL_AFTER=<n> lets the first n
     spawns proceed and fails every later clone, so tests can force
     the spawn-failure path deterministically instead of exhausting
     the thread limit. Release builds have no hook and never read
     the variable. *)
  let thread_fns =
    if t.optimize = Target.Debug then
      (* Rename the last clone definition: with a libc linked that is
         the pthread entry point, and the raw clone definition above
         it keeps its name. Renaming the first match again would
         collide with __va_clone_raw. *)
      rename_clone_to "impl" thread_fns
      ^ {|
@__va_spawn_fail_count = internal global i64 0
define i64 @__va_clone(ptr %stack) {
entry:
  %val = call ptr @__va_env_value(ptr @__va_str_env_spawn_fail_after, i64 20)
  %missing = icmp eq ptr %val, null
  br i1 %missing, label %go, label %parse
parse:
  br label %loop
loop:
  %i = phi i64 [0, %parse], [%next_i, %digit]
  %limit = phi i64 [0, %parse], [%next_limit, %digit]
  %cp = getelementptr i8, ptr %val, i64 %i
  %c = load i8, ptr %cp
  %ge0 = icmp uge i8 %c, 48
  %le9 = icmp ule i8 %c, 57
  %digit_ok = and i1 %ge0, %le9
  br i1 %digit_ok, label %digit, label %decide
digit:
  %d = sub i8 %c, 48
  %d64 = zext i8 %d to i64
  %times = mul i64 %limit, 10
  %next_limit = add i64 %times, %d64
  %next_i = add i64 %i, 1
  br label %loop
decide:
  %count = atomicrmw add ptr @__va_spawn_fail_count, i64 1 monotonic, align 8
  %fail = icmp sge i64 %count, %limit
  br i1 %fail, label %failed, label %go
failed:
  ret i64 -1
go:
  %tid = call i64 @__va_clone_impl(ptr %stack)
  ret i64 %tid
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
      {|define i64 @__va_frozen_align_up(i64 %v, i64 %a) {
entry:
  %small = icmp sle i64 %a, 1
  br i1 %small, label %done, label %calc
calc:
  %t = add i64 %v, %a
  %t2 = sub i64 %t, 1
  %t3 = udiv i64 %t2, %a
  %r = mul i64 %t3, %a
  br label %done
done:
  %out = phi i64 [%v, %entry], [%r, %calc]
  ret i64 %out
}
define i64 @__va_frozen_size_node(ptr %desc, ptr %src, ptr %anc, i64 %depth, i64 %count) {
entry:
  %deep = icmp sgt i64 %depth, 64
  br i1 %deep, label %toodeep, label %load
toodeep:
  ret i64 -2
load:
  %kind = load i64, ptr %desc
  %isslice = icmp eq i64 %kind, 1
  %isstr = icmp eq i64 %kind, 2
  %sliceorstr = or i1 %isslice, %isstr
  br i1 %sliceorstr, label %slice, label %notslice
slice:
  %data = load ptr, ptr %src
  %lenp = getelementptr i8, ptr %src, i64 8
  %len = load i64, ptr %lenp
  %fieldsp = getelementptr i8, ptr %desc, i64 32
  %fields = load ptr, ptr %fieldsp
  %elemdesc_p = getelementptr i8, ptr %fields, i64 8
  %elemdesc = load ptr, ptr %elemdesc_p
  %elemsize = load i64, ptr %elemdesc
  %elemsizep = getelementptr i8, ptr %elemdesc, i64 8
  %elemsz = load i64, ptr %elemsizep
  %bytes = mul i64 %len, %elemsz
  br label %checkanc
checkanc:
  %ai = phi i64 [0, %slice], [%ai2, %nextanc]
  %adone = icmp sge i64 %ai, %count
  br i1 %adone, label %sliceok, label %checkone
checkone:
  %ancoff = mul i64 %ai, 16
  %ancp = getelementptr i8, ptr %anc, i64 %ancoff
  %ancdata = load ptr, ptr %ancp
  %anclenp = getelementptr i8, ptr %ancp, i64 8
  %ancbytes = load i64, ptr %anclenp
  %dint = ptrtoint ptr %data to i64
  %aint = ptrtoint ptr %ancdata to i64
  %dend = add i64 %dint, %bytes
  %aend = add i64 %aint, %ancbytes
  %o1 = icmp ult i64 %dint, %aend
  %o2 = icmp ult i64 %aint, %dend
  %overlap = and i1 %o1, %o2
  %nonempty = icmp sgt i64 %bytes, 0
  %cyclic = and i1 %overlap, %nonempty
  br i1 %cyclic, label %cycle, label %nextanc
nextanc:
  %ai2 = add i64 %ai, 1
  br label %checkanc
cycle:
  ret i64 -1
sliceok:
  %pushp = getelementptr i8, ptr %anc, i64 0
  %pushoff = mul i64 %count, 16
  %push = getelementptr i8, ptr %anc, i64 %pushoff
  store ptr %data, ptr %push
  %pushlenp = getelementptr i8, ptr %push, i64 8
  store i64 %bytes, ptr %pushlenp
  %aligned = call i64 @__va_frozen_align_up(i64 %bytes, i64 16)
  br label %elemloop
elemloop:
  %i = phi i64 [0, %sliceok], [%i2, %elemnext]
  %total = phi i64 [%aligned, %sliceok], [%total2, %elemnext]
  %edone = icmp sge i64 %i, %len
  br i1 %edone, label %slicedone, label %elembody
elembody:
  %eoff = mul i64 %i, %elemsz
  %eptr = getelementptr i8, ptr %data, i64 %eoff
  %depth2 = add i64 %depth, 1
  %count2 = add i64 %count, 1
  %sub = call i64 @__va_frozen_size_node(ptr %elemdesc, ptr %eptr, ptr %anc, i64 %depth2, i64 %count2)
  %neg = icmp slt i64 %sub, 0
  br i1 %neg, label %suberr, label %elemnext
suberr:
  ret i64 %sub
elemnext:
  %total2 = add i64 %total, %sub
  %i2 = add i64 %i, 1
  br label %elemloop
slicedone:
  ret i64 %total
notslice:
  %isagg = icmp eq i64 %kind, 3
  br i1 %isagg, label %agg, label %notagg
agg:
  %nfieldsp = getelementptr i8, ptr %desc, i64 24
  %nfields = load i64, ptr %nfieldsp
  %afieldsp = getelementptr i8, ptr %desc, i64 32
  %afields = load ptr, ptr %afieldsp
  br label %aggloop
aggloop:
  %fi = phi i64 [0, %agg], [%fi2, %aggnext]
  %ftotal = phi i64 [0, %agg], [%ftotal2, %aggnext]
  %fdone = icmp sge i64 %fi, %nfields
  br i1 %fdone, label %aggdone, label %aggbody
aggbody:
  %foff = mul i64 %fi, 24
  %fptr = getelementptr i8, ptr %afields, i64 %foff
  %foffset = load i64, ptr %fptr
  %fdescp = getelementptr i8, ptr %fptr, i64 8
  %fdesc = load ptr, ptr %fdescp
  %fsrc = getelementptr i8, ptr %src, i64 %foffset
  %fdepth = add i64 %depth, 1
  %fsub = call i64 @__va_frozen_size_node(ptr %fdesc, ptr %fsrc, ptr %anc, i64 %fdepth, i64 %count)
  %fneg = icmp slt i64 %fsub, 0
  br i1 %fneg, label %ferr, label %aggnext
ferr:
  ret i64 %fsub
aggnext:
  %ftotal2 = add i64 %ftotal, %fsub
  %fi2 = add i64 %fi, 1
  br label %aggloop
aggdone:
  ret i64 %ftotal
notagg:
  %isarr = icmp eq i64 %kind, 4
  br i1 %isarr, label %arr, label %notarr
arr:
  %arrfieldsp = getelementptr i8, ptr %desc, i64 32
  %arrfields = load ptr, ptr %arrfieldsp
  %arrelem_p = getelementptr i8, ptr %arrfields, i64 8
  %arrelem = load ptr, ptr %arrelem_p
  %arrcountp = getelementptr i8, ptr %arrfields, i64 16
  %arrcount = load i64, ptr %arrcountp
  %arrelemszp = getelementptr i8, ptr %arrelem, i64 8
  %arrelemsz = load i64, ptr %arrelemszp
  br label %arrloop
arrloop:
  %ari = phi i64 [0, %arr], [%ari2, %arrnext]
  %artotal = phi i64 [0, %arr], [%artotal2, %arrnext]
  %ardone = icmp sge i64 %ari, %arrcount
  br i1 %ardone, label %arrdone, label %arrbody
arrbody:
  %aroff = mul i64 %ari, %arrelemsz
  %arsrc = getelementptr i8, ptr %src, i64 %aroff
  %ardepth = add i64 %depth, 1
  %arsub = call i64 @__va_frozen_size_node(ptr %arrelem, ptr %arsrc, ptr %anc, i64 %ardepth, i64 %count)
  %arneg = icmp slt i64 %arsub, 0
  br i1 %arneg, label %arerr, label %arrnext
arerr:
  ret i64 %arsub
arrnext:
  %artotal2 = add i64 %artotal, %arsub
  %ari2 = add i64 %ari, 1
  br label %arrloop
arrdone:
  ret i64 %artotal
notarr:
  %isopt = icmp eq i64 %kind, 5
  br i1 %isopt, label %opt, label %notopt
opt:
  %tag = load i8, ptr %src
  %some = icmp ne i8 %tag, 0
  br i1 %some, label %payload, label %zero
notopt:
  %isunion = icmp eq i64 %kind, 6
  %isenum = icmp eq i64 %kind, 8
  %unionlike = or i1 %isunion, %isenum
  br i1 %unionlike, label %union, label %notunion
union:
  %utag = load i32, ptr %src
  %utag64 = sext i32 %utag to i64
  %unfieldsp = getelementptr i8, ptr %desc, i64 24
  %unfields = load i64, ptr %unfieldsp
  %ubad = icmp sge i64 %utag64, %unfields
  %uneg = icmp slt i64 %utag64, 0
  %uinvalid = or i1 %ubad, %uneg
  br i1 %uinvalid, label %zero, label %upayload
upayload:
  %ufieldsp = getelementptr i8, ptr %desc, i64 32
  %ufields = load ptr, ptr %ufieldsp
  %uoff = mul i64 %utag64, 24
  %ufptr = getelementptr i8, ptr %ufields, i64 %uoff
  %uoffset = load i64, ptr %ufptr
  %udescp = getelementptr i8, ptr %ufptr, i64 8
  %udesc = load ptr, ptr %udescp
  %usrc = getelementptr i8, ptr %src, i64 %uoffset
  %udepth = add i64 %depth, 1
  %usub = call i64 @__va_frozen_size_node(ptr %udesc, ptr %usrc, ptr %anc, i64 %udepth, i64 %count)
  ret i64 %usub
notunion:
  %iserr = icmp eq i64 %kind, 7
  br i1 %iserr, label %errunion, label %zero
errunion:
  %etag = load i32, ptr %src
  %isok = icmp eq i32 %etag, 0
  br i1 %isok, label %payload, label %zero
payload:
  %pfieldsp = getelementptr i8, ptr %desc, i64 32
  %pfields = load ptr, ptr %pfieldsp
  %poffset = load i64, ptr %pfields
  %pdescp = getelementptr i8, ptr %pfields, i64 8
  %pdesc = load ptr, ptr %pdescp
  %psrc = getelementptr i8, ptr %src, i64 %poffset
  %pdepth = add i64 %depth, 1
  %psub = call i64 @__va_frozen_size_node(ptr %pdesc, ptr %psrc, ptr %anc, i64 %pdepth, i64 %count)
  ret i64 %psub
zero:
  ret i64 0
}
define i64 @__va_frozen_size(ptr %desc, ptr %src) {
entry:
  %anc = alloca [128 x { ptr, i64 }]
  %nested = call i64 @__va_frozen_size_node(ptr %desc, ptr %src, ptr %anc, i64 0, i64 0)
  %neg = icmp slt i64 %nested, 0
  br i1 %neg, label %err, label %ok
err:
  ret i64 %nested
ok:
  %sizep = getelementptr i8, ptr %desc, i64 8
  %size = load i64, ptr %sizep
  %root = call i64 @__va_frozen_align_up(i64 %size, i64 16)
  %total = add i64 %root, %nested
  ret i64 %total
}
define void @__va_frozen_fix(ptr %desc, ptr %src, ptr %dst, ptr %cursorp) {
entry:
  %kind = load i64, ptr %desc
  %isslice = icmp eq i64 %kind, 1
  %isstr = icmp eq i64 %kind, 2
  %sliceorstr = or i1 %isslice, %isstr
  br i1 %sliceorstr, label %slice, label %notslice
slice:
  %data = load ptr, ptr %src
  %lenp = getelementptr i8, ptr %src, i64 8
  %len = load i64, ptr %lenp
  %fieldsp = getelementptr i8, ptr %desc, i64 32
  %fields = load ptr, ptr %fieldsp
  %elemdesc_p = getelementptr i8, ptr %fields, i64 8
  %elemdesc = load ptr, ptr %elemdesc_p
  %elemszp = getelementptr i8, ptr %elemdesc, i64 8
  %elemsz = load i64, ptr %elemszp
  %elemalignp = getelementptr i8, ptr %elemdesc, i64 16
  %elemalign = load i64, ptr %elemalignp
  %bytes = mul i64 %len, %elemsz
  %cursor = load i64, ptr %cursorp
  %alignedcursor = call i64 @__va_frozen_align_up(i64 %cursor, i64 %elemalign)
  %newdata = inttoptr i64 %alignedcursor to ptr
  store ptr %newdata, ptr %dst
  call void @llvm.memcpy.p0.p0.i64(ptr %newdata, ptr %data, i64 %bytes, i1 false)
  %alignedbytes = call i64 @__va_frozen_align_up(i64 %bytes, i64 16)
  %nextcursor = add i64 %alignedcursor, %alignedbytes
  store i64 %nextcursor, ptr %cursorp
  br label %elemloop
elemloop:
  %i = phi i64 [0, %slice], [%i2, %elemnext]
  %edone = icmp sge i64 %i, %len
  br i1 %edone, label %done, label %elembody
elembody:
  %eoff = mul i64 %i, %elemsz
  %esrc = getelementptr i8, ptr %data, i64 %eoff
  %edst = getelementptr i8, ptr %newdata, i64 %eoff
  call void @__va_frozen_fix(ptr %elemdesc, ptr %esrc, ptr %edst, ptr %cursorp)
  br label %elemnext
elemnext:
  %i2 = add i64 %i, 1
  br label %elemloop
notslice:
  %isagg = icmp eq i64 %kind, 3
  br i1 %isagg, label %agg, label %notagg
agg:
  %nfieldsp = getelementptr i8, ptr %desc, i64 24
  %nfields = load i64, ptr %nfieldsp
  %afieldsp = getelementptr i8, ptr %desc, i64 32
  %afields = load ptr, ptr %afieldsp
  br label %aggloop
aggloop:
  %fi = phi i64 [0, %agg], [%fi2, %aggnext]
  %fdone = icmp sge i64 %fi, %nfields
  br i1 %fdone, label %done, label %aggbody
aggbody:
  %foff = mul i64 %fi, 24
  %fptr = getelementptr i8, ptr %afields, i64 %foff
  %foffset = load i64, ptr %fptr
  %fdescp = getelementptr i8, ptr %fptr, i64 8
  %fdesc = load ptr, ptr %fdescp
  %fsrc = getelementptr i8, ptr %src, i64 %foffset
  %fdst = getelementptr i8, ptr %dst, i64 %foffset
  call void @__va_frozen_fix(ptr %fdesc, ptr %fsrc, ptr %fdst, ptr %cursorp)
  br label %aggnext
aggnext:
  %fi2 = add i64 %fi, 1
  br label %aggloop
notagg:
  %isarr = icmp eq i64 %kind, 4
  br i1 %isarr, label %arr, label %notarr
arr:
  %arrfieldsp = getelementptr i8, ptr %desc, i64 32
  %arrfields = load ptr, ptr %arrfieldsp
  %arrelem_p = getelementptr i8, ptr %arrfields, i64 8
  %arrelem = load ptr, ptr %arrelem_p
  %arrcountp = getelementptr i8, ptr %arrfields, i64 16
  %arrcount = load i64, ptr %arrcountp
  %arrelemszp = getelementptr i8, ptr %arrelem, i64 8
  %arrelemsz = load i64, ptr %arrelemszp
  br label %arrloop
arrloop:
  %ari = phi i64 [0, %arr], [%ari2, %arrnext]
  %ardone = icmp sge i64 %ari, %arrcount
  br i1 %ardone, label %done, label %arrbody
arrbody:
  %aroff = mul i64 %ari, %arrelemsz
  %arsrc = getelementptr i8, ptr %src, i64 %aroff
  %ardst = getelementptr i8, ptr %dst, i64 %aroff
  call void @__va_frozen_fix(ptr %arrelem, ptr %arsrc, ptr %ardst, ptr %cursorp)
  br label %arrnext
arrnext:
  %ari2 = add i64 %ari, 1
  br label %arrloop
notarr:
  %isopt = icmp eq i64 %kind, 5
  br i1 %isopt, label %opt, label %notopt
opt:
  %tag = load i8, ptr %src
  %some = icmp ne i8 %tag, 0
  br i1 %some, label %payload, label %done
notopt:
  %isunion = icmp eq i64 %kind, 6
  %isenum = icmp eq i64 %kind, 8
  %unionlike = or i1 %isunion, %isenum
  br i1 %unionlike, label %union, label %notunion
union:
  %utag = load i32, ptr %src
  %utag64 = sext i32 %utag to i64
  %unfieldsp = getelementptr i8, ptr %desc, i64 24
  %unfields = load i64, ptr %unfieldsp
  %ubad = icmp sge i64 %utag64, %unfields
  %uneg = icmp slt i64 %utag64, 0
  %uinvalid = or i1 %ubad, %uneg
  br i1 %uinvalid, label %done, label %upayload
upayload:
  %ufieldsp = getelementptr i8, ptr %desc, i64 32
  %ufields = load ptr, ptr %ufieldsp
  %uoff = mul i64 %utag64, 24
  %ufptr = getelementptr i8, ptr %ufields, i64 %uoff
  %uoffset = load i64, ptr %ufptr
  %udescp = getelementptr i8, ptr %ufptr, i64 8
  %udesc = load ptr, ptr %udescp
  %usrc = getelementptr i8, ptr %src, i64 %uoffset
  %udst = getelementptr i8, ptr %dst, i64 %uoffset
  call void @__va_frozen_fix(ptr %udesc, ptr %usrc, ptr %udst, ptr %cursorp)
  br label %done
notunion:
  %iserr = icmp eq i64 %kind, 7
  br i1 %iserr, label %errunion, label %done
errunion:
  %etag = load i32, ptr %src
  %isok = icmp eq i32 %etag, 0
  br i1 %isok, label %payload, label %done
payload:
  %pfieldsp = getelementptr i8, ptr %desc, i64 32
  %pfields = load ptr, ptr %pfieldsp
  %poffset = load i64, ptr %pfields
  %pdescp = getelementptr i8, ptr %pfields, i64 8
  %pdesc = load ptr, ptr %pdescp
  %psrc = getelementptr i8, ptr %src, i64 %poffset
  %pdst = getelementptr i8, ptr %dst, i64 %poffset
  call void @__va_frozen_fix(ptr %pdesc, ptr %psrc, ptr %pdst, ptr %cursorp)
  br label %done
done:
  ret void
}
define void @__va_frozen_copy(ptr %desc, ptr %src, ptr %dst) {
entry:
  %sizep = getelementptr i8, ptr %desc, i64 8
  %size = load i64, ptr %sizep
  call void @llvm.memcpy.p0.p0.i64(ptr %dst, ptr %src, i64 %size, i1 false)
  %root = call i64 @__va_frozen_align_up(i64 %size, i64 16)
  %dstint = ptrtoint ptr %dst to i64
  %cursor = add i64 %dstint, %root
  %cursorp = alloca i64
  store i64 %cursor, ptr %cursorp
  call void @__va_frozen_fix(ptr %desc, ptr %src, ptr %dst, ptr %cursorp)
  ret void
}
|};
      {|
define void @__va_sync_decref_free(ptr %state) {
entry:
  %old = atomicrmw sub ptr %state, i64 1 seq_cst, align 8
  %last = icmp eq i64 %old, 1
  br i1 %last, label %free, label %done
free:
  %ctxp = getelementptr i8, ptr %state, i64 8
  %ctx = load ptr, ptr %ctxp
  %codep = getelementptr i8, ptr %state, i64 64
  %code = load ptr, ptr %codep
  %envp = getelementptr i8, ptr %state, i64 72
  %env = load ptr, ptr %envp
  %totalp = getelementptr i8, ptr %state, i64 80
  %total = load i64, ptr %totalp
  %alignp = getelementptr i8, ptr %state, i64 88
  %align = load i64, ptr %alignp
  call void %code(ptr %env, ptr %ctx, ptr %state, i64 %total, i64 %align)
  br label %done
done:
  ret void
}
define void @__va_sync_lock(ptr %state) {
entry:
  br label %loop
loop:
  %lockp = getelementptr i8, ptr %state, i64 96
  %prev = atomicrmw xchg ptr %lockp, i32 1 seq_cst, align 4
  %got = icmp eq i32 %prev, 0
  br i1 %got, label %done, label %wait
wait:
  call void @__va_futex_wait_timeout(ptr %lockp, i32 1, i64 100000)
  br label %loop
done:
  ret void
}
define void @__va_sync_unlock(ptr %state) {
entry:
  %lockp = getelementptr i8, ptr %state, i64 96
  store atomic i32 0, ptr %lockp seq_cst, align 4
  call void @__va_futex_wake(ptr %lockp)
  ret void
}
define void @__va_sync_grant_all(ptr %state, i64 %headoff, i64 %tailoff) {
entry:
  br label %loop
loop:
  %headp = getelementptr i8, ptr %state, i64 %headoff
  %head = load ptr, ptr %headp
  %empty = icmp eq ptr %head, null
  br i1 %empty, label %done, label %pop
pop:
  %next = load ptr, ptr %head
  store ptr %next, ptr %headp
  %islast = icmp eq ptr %next, null
  br i1 %islast, label %clear, label %grant
clear:
  %tailp = getelementptr i8, ptr %state, i64 %tailoff
  store ptr null, ptr %tailp
  br label %grant
grant:
  %grantedp = getelementptr i8, ptr %head, i64 8
  store i32 1, ptr %grantedp
  %statep = getelementptr i8, ptr %head, i64 12
  store i32 1, ptr %statep
  call void @__va_futex_wake(ptr %statep)
  br label %loop
done:
  ret void
}
define void @__va_sync_sender_drop(ptr %state) {
entry:
  call void @__va_sync_lock(ptr %state)
  %countp = getelementptr i8, ptr %state, i64 136
  %count = load i64, ptr %countp
  %next = sub i64 %count, 1
  store i64 %next, ptr %countp
  %zero = icmp eq i64 %next, 0
  br i1 %zero, label %grant, label %unlock
grant:
  call void @__va_sync_grant_all(ptr %state, i64 176, i64 184)
  br label %unlock
unlock:
  call void @__va_sync_unlock(ptr %state)
  call void @__va_sync_decref_free(ptr %state)
  ret void
}
define void @__va_sync_receiver_drop(ptr %state) {
entry:
  call void @__va_sync_lock(ptr %state)
  %countp = getelementptr i8, ptr %state, i64 144
  %count = load i64, ptr %countp
  %next = sub i64 %count, 1
  store i64 %next, ptr %countp
  %zero = icmp eq i64 %next, 0
  br i1 %zero, label %grant, label %unlock
grant:
  call void @__va_sync_grant_all(ptr %state, i64 160, i64 168)
  br label %unlock
unlock:
  call void @__va_sync_unlock(ptr %state)
  call void @__va_sync_decref_free(ptr %state)
  ret void
}
define void @__va_detach_state(ptr %state) {
entry:
  %scoped = call i1 @__va_scope_registered(ptr %state)
  br i1 %scoped, label %done, label %real
real:
  call void @__va_state_lock(ptr %state)
  %donep = getelementptr i8, ptr %state, i64 4
  %donev = load i32, ptr %donep
  %detp = getelementptr i8, ptr %state, i64 8
  store i32 1, ptr %detp
  %old = atomicrmw add ptr @__va_detached_live, i32 1 monotonic, align 4
  call void @__va_state_unlock(ptr %state)
  %isdone = icmp ne i32 %donev, 0
  br i1 %isdone, label %checkpanic, label %done
checkpanic:
  %panic = load i32, ptr %state
  %ispanic = icmp ne i32 %panic, 0
  br i1 %ispanic, label %panicpath, label %free
panicpath:
  call void @__va_panic_print_state(ptr %state)
  call void @__va_exit(i32 101)
  br label %done
free:
  call void @__va_wait_thread_exit(ptr %state)
  call void @__va_scope_unregister(ptr %state)
  %stackp = getelementptr i8, ptr %state, i64 32
  %stack = load ptr, ptr %stackp
  call void @__va_free_untracked(ptr %stack, i64 1052672)
  %tlsp = getelementptr i8, ptr %state, i64 24
  %tls = load ptr, ptr %tlsp
  call void @__va_free_untracked(ptr %tls, i64 131072)
  %altp = getelementptr i8, ptr %state, i64 56
  %alt = load ptr, ptr %altp
  call void @__va_free_untracked(ptr %alt, i64 8192)
  call void @__va_free_untracked(ptr %state, i64 65536)
  br label %done
done:
  ret void
}
|};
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
define void @__va_panic_snapshot(ptr %state) cold {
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
define void @__va_panic_print_state(ptr %state) cold {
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
         deadline_ns i64, wake_fd i64, lock i32, watchers i64,
         refs i64 at offset 48}. Root is a null node (never
         cancelled). child/deadline/scope nodes are allocated here
         and linked to the parent with a zero ownership count;
         owned nodes from with_cancel(alloc) are initialized in
         place in caller-allocator storage by __va_backdrop_init
         with a count of one. is_done walks the parent chain. Node
         memory is retained after close so view copies observe
         Canceled instead of dangling; the wake descriptor is
         released after watcher drain (see the cancellation
         runtime). *)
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
  %result = phi ptr [null, %oom], [%node, %init]
  ret ptr %result
}
define void @__va_backdrop_cancel(ptr %node) {
entry:
  %isnull = icmp eq ptr %node, null
  br i1 %isnull, label %done, label %set
set:
  %pair = cmpxchg ptr %node, i64 0, i64 1 acq_rel monotonic, align 8
  call void @__va_backdrop_wake(ptr %node)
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
  %old = atomicrmw xchg ptr %node, i64 2 acq_rel, align 8
  call void @__va_backdrop_wake(ptr %node)
  call void @__va_backdrop_release_wake(ptr %node)
  br label %done
done:
  ret void
}
define i32 @__va_backdrop_done_kind(ptr %node) {
entry:
  %now = call i64 @__va_now_ns()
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
  %past = icmp sge i64 %now, %dl
  %expired = and i1 %hasdl, %past
  br i1 %expired, label %expiredlabel, label %deadline_next
deadline_next:
  %dpp = getelementptr i8, ptr %dcur, i64 8
  %dparent = load ptr, ptr %dpp
  br label %deadline_loop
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
