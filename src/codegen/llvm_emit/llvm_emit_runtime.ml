open Va_base
open Va_mir

let kind_code = function
  | Mir.Trap_overflow -> 1
  | Mir.Trap_div_by_zero -> 2
  | Mir.Trap_shift -> 3
  | Mir.Trap_bounds -> 4
  | Mir.Trap_null_unwrap -> 5
  | Mir.Trap_unreachable -> 6
  | Mir.Trap_panic -> 7

let kind_message = function
  | Mir.Trap_overflow -> "integer overflow"
  | Mir.Trap_div_by_zero -> "division by zero"
  | Mir.Trap_shift -> "shift count out of range"
  | Mir.Trap_bounds -> "index out of bounds"
  | Mir.Trap_null_unwrap -> "unwrap of null optional"
  | Mir.Trap_unreachable -> "impossible branch reached"
  | Mir.Trap_panic -> "explicit panic"

type syscall3 = {
  asm : string;
  constraints : string;
  write_nr : int;
  exit_nr : int;
  wide : bool;
}

let syscall3 (t : Target.t) : syscall3 option =
  let open Target in
  match (t.arch, t.os) with
  | X86_64, Linux ->
      Some
        {
          asm = "syscall";
          constraints = "={rax},{rax},{rdi},{rsi},{rdx},~{rcx},~{r11},~{memory}";
          write_nr = 1;
          exit_nr = 231;
          (* exit_group: detached threads must not keep process alive *)
          wide = true;
        }
  | X86_64, Macos ->
      Some
        {
          asm = "syscall";
          constraints = "={rax},{rax},{rdi},{rsi},{rdx},~{rcx},~{r11},~{memory}";
          write_nr = 0x2000004;
          exit_nr = 0x2000001;
          wide = true;
        }
  | X86_64, Freebsd ->
      Some
        {
          asm = "syscall";
          constraints = "={rax},{rax},{rdi},{rsi},{rdx},~{rcx},~{r11},~{memory}";
          write_nr = 4;
          exit_nr = 1;
          wide = true;
        }
  | Aarch64, Linux ->
      Some
        {
          asm = "svc #0";
          constraints = "={x0},{x8},{x0},{x1},{x2},~{memory}";
          write_nr = 64;
          exit_nr = 94;
          wide = true;
        }
  | Aarch64, Macos ->
      Some
        {
          asm = "svc #0x80";
          constraints = "={x0},{x16},{x0},{x1},{x2},~{memory}";
          write_nr = 0x2000004;
          exit_nr = 0x2000001;
          wide = true;
        }
  | Aarch64, Freebsd ->
      Some
        {
          asm = "svc #0";
          constraints = "={x0},{x8},{x0},{x1},{x2},~{memory}";
          write_nr = 4;
          exit_nr = 1;
          wide = true;
        }
  | Riscv64, Linux ->
      Some
        {
          asm = "ecall";
          constraints = "={a0},{a7},{a0},{a1},{a2},~{memory}";
          write_nr = 64;
          exit_nr = 94;
          wide = true;
        }
  | Riscv64, Freebsd ->
      Some
        {
          asm = "ecall";
          constraints = "={a0},{a7},{a0},{a1},{a2},~{memory}";
          write_nr = 4;
          exit_nr = 1;
          wide = true;
        }
  | X86, (Linux | Freebsd) ->
      Some
        {
          asm = "int $$0x80";
          constraints = "={eax},{eax},{ebx},{ecx},{edx},~{memory}";
          write_nr = 4;
          exit_nr = 1;
          wide = false;
        }
  | Arm, (Linux | Freebsd) ->
      Some
        {
          asm = "svc #0";
          constraints = "={r0},{r7},{r0},{r1},{r2},~{memory}";
          write_nr = 4;
          exit_nr = 1;
          wide = false;
        }
  | (X86_64 | Aarch64 | Riscv64 | X86 | Arm | Wasm32), (Windows | Freestanding)
  | Wasm32, (Linux | Macos | Freebsd)
  | (X86 | Arm | Riscv64), Macos ->
      None

let esc s =
  let buf = Buffer.create (String.length s * 2) in
  String.iter
    (fun c ->
      match c with
      | '"' -> Buffer.add_string buf "\\22"
      | '\\' -> Buffer.add_string buf "\\5C"
      | '\n' -> Buffer.add_string buf "\\0A"
      | c when Char.code c >= 32 && Char.code c < 127 -> Buffer.add_char buf c
      | c -> Buffer.add_string buf (Printf.sprintf "\\%02X" (Char.code c)))
    s;
  Buffer.contents buf

let str_global name s =
  Printf.sprintf "@%s = private unnamed_addr constant [%d x i8] c\"%s\"\n" name
    (String.length s) (esc s)

let write_exit_fns (t : Target.t) =
  let bits = t.ptr_bits in
  match t.os with
  | Target.Windows ->
      Printf.sprintf
        {|
declare ptr @GetStdHandle(i32)
declare i32 @WriteFile(ptr, ptr, i32, ptr, ptr)
declare void @ExitProcess(i32)

define internal void @__va_write(ptr %%p, i%d %%n) {
entry:
  %%h = call ptr @GetStdHandle(i32 -12)
  %%written = alloca i32
  %%len32 = trunc i%d %%n to i32
  %%ok = call i32 @WriteFile(ptr %%h, ptr %%p, i32 %%len32, ptr %%written, ptr null)
  ret void
}

define internal void @__va_exit(i32 %%code) noreturn {
entry:
  call void @ExitProcess(i32 %%code)
  call void @llvm.trap()
  ret void
}
|}
        bits bits
  | Target.Linux | Target.Macos | Target.Freebsd | Target.Freestanding -> (
      match syscall3 t with
      | Some sys when sys.wide ->
          Printf.sprintf
            {|
define internal void @__va_write(ptr %%p, i%d %%n) {
entry:
  %%ignored = call i64 asm sideeffect %S, %S(i64 %d, i64 2, ptr %%p, i64 %%n)
  ret void
}

define internal void @__va_exit(i32 %%code) noreturn {
entry:
  %%wide = sext i32 %%code to i64
  %%ignored = call i64 asm sideeffect %S, %S(i64 %d, i64 %%wide, ptr null, i64 0)
  call void @llvm.trap()
  ret void
}
|}
            bits sys.asm sys.constraints sys.write_nr sys.asm sys.constraints
            sys.exit_nr
      | Some sys ->
          Printf.sprintf
            {|
define internal void @__va_write(ptr %%p, i%d %%n) {
entry:
  %%ignored = call i32 asm sideeffect %S, %S(i32 %d, i32 2, ptr %%p, i32 %%n)
  ret void
}

define internal void @__va_exit(i32 %%code) noreturn {
entry:
  %%ignored = call i32 asm sideeffect %S, %S(i32 %d, i32 %%code, ptr null, i32 0)
  call void @llvm.trap()
  ret void
}
|}
            bits sys.asm sys.constraints sys.write_nr sys.asm sys.constraints
            sys.exit_nr
      | None ->
          Printf.sprintf
            {|
define internal void @__va_write(ptr %%p, i%d %%n) {
entry:
  ret void
}

define internal void @__va_exit(i32 %%code) noreturn {
entry:
  call void @llvm.trap()
  ret void
}
|}
            bits)

let weak_mem_fns =
  {|
define weak ptr @memcpy(ptr %dst, ptr %src, i64 %n) {
entry:
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%next, %body]
  %done = icmp uge i64 %i, %n
  br i1 %done, label %exit, label %body
body:
  %sp = getelementptr i8, ptr %src, i64 %i
  %c = load i8, ptr %sp
  %dp = getelementptr i8, ptr %dst, i64 %i
  store i8 %c, ptr %dp
  %next = add i64 %i, 1
  br label %loop
exit:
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
  br i1 %done, label %exit, label %body
body:
  %next = sub i64 %i, 1
  %sp = getelementptr i8, ptr %src, i64 %next
  %c = load i8, ptr %sp
  %dp = getelementptr i8, ptr %dst, i64 %next
  store i8 %c, ptr %dp
  br label %loop
exit:
  ret ptr %dst
}

define weak ptr @memset(ptr %dst, i32 %v, i64 %n) {
entry:
  %byte = trunc i32 %v to i8
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%next, %body]
  %done = icmp uge i64 %i, %n
  br i1 %done, label %exit, label %body
body:
  %dp = getelementptr i8, ptr %dst, i64 %i
  store i8 %byte, ptr %dp
  %next = add i64 %i, 1
  br label %loop
exit:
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

let emit (t : Target.t) =
  let bits = t.ptr_bits in
  let tls =
    if Llvm_emit_thread.is_linux_x86_64 t then "thread_local(localexec) "
    else ""
  in
  let debug_assert_body =
    match t.mode with
    | Target.Release_fast -> "  ret void\n"
    | Target.Debug | Target.Release_safe | Target.Release_small ->
        Printf.sprintf
          "  call void @__va_assert(i1 %%cond, { ptr, i%d } %%msg, ptr %%fn, \
           i%d %%fnlen)\n\
          \  ret void\n"
          bits bits
  in
  String.concat ""
    [
      str_global "__va_str_panic_prefix" "thread 0 panicked: ";
      str_global "__va_str_newline" "\n";
      str_global "__va_str_backtrace" "\nstack backtrace:\n";
      str_global "__va_str_frame_prefix" "   ";
      str_global "__va_str_colon" ": ";
      str_global "__va_str_at" " at ";
      str_global "__va_str_assert" "assertion failed";
      str_global "__va_str_backtrace_env" "VA_BACKTRACE=";
      Printf.sprintf "@__va_panic_flag = internal %sglobal i32 0\n" tls;
      Printf.sprintf "@__va_panic_msg = internal %sglobal ptr null\n" tls;
      Printf.sprintf "@__va_panic_msg_len = internal %sglobal i%d 0\n" tls bits;
      Printf.sprintf "@__va_panic_fn = internal %sglobal ptr null\n" tls;
      Printf.sprintf "@__va_panic_loc = internal %sglobal ptr null\n" tls;
      Printf.sprintf "@__va_panic_loc_len = internal %sglobal i%d 0\n" tls bits;
      "@__va_argc = internal global i64 0\n";
      "@__va_argv = internal global ptr null\n";
      "@__va_envp = internal global ptr null\n";
      Printf.sprintf "@__va_frame_depth = internal %sglobal i32 0\n" tls;
      Printf.sprintf
        "@__va_frames = internal %sglobal [128 x ptr] zeroinitializer\n" tls;
      Printf.sprintf
        "@__va_frame_lens = internal %sglobal [128 x i%d] zeroinitializer\n" tls
        bits;
      Printf.sprintf "@__va_snap_depth = internal %sglobal i32 0\n" tls;
      Printf.sprintf
        "@__va_snap_frames = internal %sglobal [128 x ptr] zeroinitializer\n"
        tls;
      Printf.sprintf
        "@__va_snap_lens = internal %sglobal [128 x i%d] zeroinitializer\n" tls
        bits;
      Printf.sprintf "@__va_panic_fn_len = internal %sglobal i%d 0\n" tls bits;
      "declare void @llvm.trap()\n"
      ^ "define internal i32 @__va_memcmp(ptr %a, ptr %b, i64 %n) {\n"
      ^ "entry:\n  br label %loop\n"
      ^ "loop:\n  %i = phi i64 [0, %entry], [%next, %inc]\n"
      ^ "  %done = icmp uge i64 %i, %n\n  br i1 %done, label %eq, label %body\n"
      ^ "body:\n  %pa = getelementptr i8, ptr %a, i64 %i\n"
      ^ "  %pb = getelementptr i8, ptr %b, i64 %i\n"
      ^ "  %ca = load i8, ptr %pa\n  %cb = load i8, ptr %pb\n"
      ^ "  %diff = icmp ne i8 %ca, %cb\n  br i1 %diff, label %ne, label %inc\n"
      ^ "inc:\n  %next = add i64 %i, 1\n  br label %loop\n"
      ^ "eq:\n  ret i32 0\nne:\n  ret i32 1\n}\n";
      write_exit_fns t;
      weak_mem_fns;
      alloc_fns t;
      stack_guard_fns t;
      Llvm_emit_thread.emit t;
      Printf.sprintf
        {|define internal void @__va_write_str(ptr %%p, i%d %%n) {
entry:
  %%isnull = icmp eq ptr %%p, null
  br i1 %%isnull, label %%done, label %%go
go:
  call void @__va_write(ptr %%p, i%d %%n)
  br label %%done
done:
  ret void
}

define internal i32 @__va_backtrace_mode() {
entry:
  %%envp = load ptr, ptr @__va_envp
  %%isnull = icmp eq ptr %%envp, null
  br i1 %%isnull, label %%default, label %%scan
default:
  ret i32 1
scan:
  br label %%loop
loop:
  %%i = phi i64 [0, %%scan], [%%next, %%cont]
  %%slot = getelementptr ptr, ptr %%envp, i64 %%i
  %%enventry = load ptr, ptr %%slot
  %%done = icmp eq ptr %%enventry, null
  br i1 %%done, label %%default2, label %%check
default2:
  ret i32 1
check:
  %%cmp = call i32 @__va_memcmp(ptr %%enventry, ptr @__va_str_backtrace_env, i64 13)
  %%match = icmp eq i32 %%cmp, 0
  br i1 %%match, label %%found, label %%cont
cont:
  %%next = add i64 %%i, 1
  br label %%loop
found:
  %%valp = getelementptr i8, ptr %%enventry, i64 13
  %%val = load i8, ptr %%valp
  %%is0 = icmp eq i8 %%val, 48
  br i1 %%is0, label %%zero, label %%full
zero:
  ret i32 0
full:
  %%isf = icmp eq i8 %%val, 102
  %%mode = select i1 %%isf, i32 2, i32 1
  ret i32 %%mode
}

define internal void @__va_write_u32(i32 %%n) {
entry:
  %%buf = alloca [12 x i8]
  %%end = getelementptr i8, ptr %%buf, i64 12
  br label %%loop
loop:
  %%cur = phi ptr [%%end, %%entry], [%%prev, %%body]
  %%v = phi i32 [%%n, %%entry], [%%q, %%body]
  %%q = udiv i32 %%v, 10
  %%r = urem i32 %%v, 10
  %%digit = add i32 %%r, 48
  %%digit8 = trunc i32 %%digit to i8
  %%prev = getelementptr i8, ptr %%cur, i64 -1
  store i8 %%digit8, ptr %%prev
  %%more = icmp ne i32 %%q, 0
  br i1 %%more, label %%body, label %%done
body:
  br label %%loop
done:
  %%len64 = ptrtoint ptr %%end to i%d
  %%start64 = ptrtoint ptr %%prev to i%d
  %%len = sub i%d %%len64, %%start64
  call void @__va_write(ptr %%prev, i%d %%len)
  ret void
}

define void @__va_frame_push(ptr %%name, i%d %%len) {
entry:
  %%depth = load i32, ptr @__va_frame_depth
  %%full = icmp uge i32 %%depth, 128
  br i1 %%full, label %%done, label %%push
push:
  %%idx = sext i32 %%depth to i64
  %%slot = getelementptr [128 x ptr], ptr @__va_frames, i64 0, i64 %%idx
  store ptr %%name, ptr %%slot
  %%lslot = getelementptr [128 x i%d], ptr @__va_frame_lens, i64 0, i64 %%idx
  store i%d %%len, ptr %%lslot
  %%next = add i32 %%depth, 1
  store i32 %%next, ptr @__va_frame_depth
  br label %%done
done:
  ret void
}

define void @__va_frame_pop() {
entry:
  %%depth = load i32, ptr @__va_frame_depth
  %%empty = icmp eq i32 %%depth, 0
  br i1 %%empty, label %%done, label %%pop
pop:
  %%next = sub i32 %%depth, 1
  store i32 %%next, ptr @__va_frame_depth
  br label %%done
done:
  ret void
}

define internal void @__va_snapshot_frames() {
entry:
  %%depth = load i32, ptr @__va_frame_depth
  store i32 %%depth, ptr @__va_snap_depth
  br label %%loop
loop:
  %%i = phi i32 [0, %%entry], [%%next, %%body]
  %%done = icmp uge i32 %%i, %%depth
  br i1 %%done, label %%exit, label %%body
body:
  %%idx = sext i32 %%i to i64
  %%src = getelementptr [128 x ptr], ptr @__va_frames, i64 0, i64 %%idx
  %%name = load ptr, ptr %%src
  %%dst = getelementptr [128 x ptr], ptr @__va_snap_frames, i64 0, i64 %%idx
  store ptr %%name, ptr %%dst
  %%lsrc = getelementptr [128 x i%d], ptr @__va_frame_lens, i64 0, i64 %%idx
  %%len = load i%d, ptr %%lsrc
  %%ldst = getelementptr [128 x i%d], ptr @__va_snap_lens, i64 0, i64 %%idx
  store i%d %%len, ptr %%ldst
  %%next = add i32 %%i, 1
  br label %%loop
exit:
  ret void
}

define void @__va_set_panic_loc(ptr %%loc, i%d %%len) {
entry:
  %%flag = load i32, ptr @__va_panic_flag
  %%already = icmp ne i32 %%flag, 0
  br i1 %%already, label %%done, label %%set
set:
  store ptr %%loc, ptr @__va_panic_loc
  store i%d %%len, ptr @__va_panic_loc_len
  br label %%done
done:
  ret void
}

define void @__va_start(i64 %%argc, ptr %%argv, ptr %%envp) {
entry:
  store i64 %%argc, ptr @__va_argc
  store ptr %%argv, ptr @__va_argv
  store ptr %%envp, ptr @__va_envp
  %%status = call i32 @__va_main_entry()
  call void @__va_exit(i32 %%status)
  ret void
}

|}
        bits bits bits bits bits bits bits bits bits bits bits bits bits bits
        bits
      ^ Printf.sprintf
          {|define void @__va_panic_print() {
entry:
  call void @__va_write(ptr @__va_str_panic_prefix, i%d 19)
  %%msg = load ptr, ptr @__va_panic_msg
  %%msglen = load i%d, ptr @__va_panic_msg_len
  call void @__va_write_str(ptr %%msg, i%d %%msglen)
  %%loc = load ptr, ptr @__va_panic_loc
  %%loclen = load i%d, ptr @__va_panic_loc_len
  %%hasloc = icmp ne ptr %%loc, null
  br i1 %%hasloc, label %%printloc, label %%afterloc
printloc:
  call void @__va_write(ptr @__va_str_at, i%d 4)
  call void @__va_write_str(ptr %%loc, i%d %%loclen)
  br label %%afterloc
afterloc:
  call void @__va_write(ptr @__va_str_newline, i%d 1)
  %%mode = call i32 @__va_backtrace_mode()
  %%fullmode = icmp eq i32 %%mode, 2
  %%show = icmp ne i32 %%mode, 0
  br i1 %%show, label %%bt, label %%exit
bt:
  call void @__va_write(ptr @__va_str_backtrace, i%d 18)
  %%depth = load i32, ptr @__va_snap_depth
  %%limit = select i1 %%fullmode, i32 %%depth, i32 32
  br label %%loop
loop:
  %%i = phi i32 [0, %%bt], [%%next, %%body]
  %%done = icmp uge i32 %%i, %%limit
  %%past = icmp uge i32 %%i, %%depth
  %%stop = or i1 %%done, %%past
  br i1 %%stop, label %%exit, label %%body
body:
  %%rev = sub i32 %%depth, 1
  %%idx32 = sub i32 %%rev, %%i
  %%idx = sext i32 %%idx32 to i64
  call void @__va_write(ptr @__va_str_frame_prefix, i%d 3)
  call void @__va_write_u32(i32 %%i)
  call void @__va_write(ptr @__va_str_colon, i%d 2)
  %%slot = getelementptr [128 x ptr], ptr @__va_snap_frames, i64 0, i64 %%idx
  %%name = load ptr, ptr %%slot
  %%lslot = getelementptr [128 x i%d], ptr @__va_snap_lens, i64 0, i64 %%idx
  %%len = load i%d, ptr %%lslot
  call void @__va_write_str(ptr %%name, i%d %%len)
  call void @__va_write(ptr @__va_str_newline, i%d 1)
  %%next = add i32 %%i, 1
  br label %%loop
exit:
  ret void
}

define void @__va_panic_print_exit() noreturn {
entry:
  call void @__va_panic_print()
  call void @__va_exit(i32 101)
  ret void
}

define void @__va_panic_set(ptr %%msg, i%d %%msglen, ptr %%fn, i%d %%fnlen) {
entry:
  %%flag = load i32, ptr @__va_panic_flag
  %%already = icmp ne i32 %%flag, 0
  br i1 %%already, label %%double, label %%set
double:
  call void @__va_panic_print_exit()
  br label %%done
set:
  call void @__va_snapshot_frames()
  store i32 1, ptr @__va_panic_flag
  store ptr %%msg, ptr @__va_panic_msg
  store i%d %%msglen, ptr @__va_panic_msg_len
  store ptr %%fn, ptr @__va_panic_fn
  store i%d %%fnlen, ptr @__va_panic_fn_len
  br label %%done
done:
  ret void
}

define void @__va_assert(i1 %%cond, { ptr, i%d } %%msg, ptr %%fn, i%d %%fnlen) {
entry:
  br i1 %%cond, label %%ok, label %%fail
fail:
  %%p = extractvalue { ptr, i%d } %%msg, 0
  %%n = extractvalue { ptr, i%d } %%msg, 1
  %%isnull = icmp eq ptr %%p, null
  %%usep = select i1 %%isnull, ptr @__va_str_assert, ptr %%p
  %%usen = select i1 %%isnull, i%d 16, i%d %%n
  call void @__va_panic_set(ptr %%usep, i%d %%usen, ptr %%fn, i%d %%fnlen)
  br label %%ok
ok:
  ret void
}

define void @__va_debug_assert(i1 %%cond, { ptr, i%d } %%msg, ptr %%fn, i%d %%fnlen) {
entry:
%s}
|}
          bits bits bits bits bits bits bits bits bits bits bits bits bits bits
          bits bits bits bits bits bits bits bits bits bits bits bits bits bits
          debug_assert_body;
    ]
