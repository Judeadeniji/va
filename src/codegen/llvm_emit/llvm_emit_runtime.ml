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
  | ( (X86_64 | Aarch64 | Riscv64 | X86 | Arm | Wasm32),
      (Windows | Wasi | Freestanding) )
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
  | Target.Linux | Target.Macos | Target.Freebsd | Target.Wasi
  | Target.Freestanding -> (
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

(* Is stderr a terminal? ioctl(2, TCGETS/TIOCGETA) on Unix,
   GetConsoleMode on Windows; never on freestanding/wasm. *)
let isatty_fn (t : Target.t) =
  let open Target in
  match t.os with
  | Windows ->
      {|
declare i32 @GetConsoleMode(ptr, ptr)

define internal i1 @__va_stdout_isatty() {
entry:
  %h = call ptr @GetStdHandle(i32 -11)
  %mode = alloca i32
  %ok = call i32 @GetConsoleMode(ptr %h, ptr %mode)
  %is = icmp ne i32 %ok, 0
  ret i1 %is
}

define internal i1 @__va_stderr_isatty() {
entry:
  %h = call ptr @GetStdHandle(i32 -12)
  %mode = alloca i32
  %ok = call i32 @GetConsoleMode(ptr %h, ptr %mode)
  %is = icmp ne i32 %ok, 0
  ret i1 %is
}
|}
  | Linux | Macos | Freebsd -> (
      let ioctl =
        match (t.arch, t.os) with
        | X86_64, Linux -> Some (16, 21505)
        | Aarch64, Linux | Riscv64, Linux -> Some (29, 21505)
        | (X86 | Arm), Linux -> Some (54, 21505)
        | _, Macos -> Some (0x2000036, 2151961613)
        | _, Freebsd -> Some (54, 2151961613)
        | _ -> None
      in
      match (syscall3 t, ioctl) with
      | Some sys, Some (nr, request) when sys.wide ->
          Printf.sprintf
            {|
define internal i1 @__va_stdout_isatty() {
entry:
  %%buf = alloca [64 x i8]
  %%r = call i64 asm sideeffect %S, %S(i64 %d, i64 1, i64 %d, ptr %%buf)
  %%is = icmp eq i64 %%r, 0
  ret i1 %%is
}

define internal i1 @__va_stderr_isatty() {
entry:
  %%buf = alloca [64 x i8]
  %%r = call i64 asm sideeffect %S, %S(i64 %d, i64 2, i64 %d, ptr %%buf)
  %%is = icmp eq i64 %%r, 0
  ret i1 %%is
}
|}
            sys.asm sys.constraints nr request sys.asm sys.constraints nr
            request
      | Some sys, Some (nr, request) ->
          Printf.sprintf
            {|
define internal i1 @__va_stdout_isatty() {
entry:
  %%buf = alloca [64 x i8]
  %%r = call i32 asm sideeffect %S, %S(i32 %d, i32 1, i32 %d, ptr %%buf)
  %%is = icmp eq i32 %%r, 0
  ret i1 %%is
}

define internal i1 @__va_stderr_isatty() {
entry:
  %%buf = alloca [64 x i8]
  %%r = call i32 asm sideeffect %S, %S(i32 %d, i32 2, i32 %d, ptr %%buf)
  %%is = icmp eq i32 %%r, 0
  ret i1 %%is
}
|}
            sys.asm sys.constraints nr request sys.asm sys.constraints nr
            request
      | _ ->
          {|
define internal i1 @__va_stdout_isatty() {
entry:
  ret i1 false
}

define internal i1 @__va_stderr_isatty() {
entry:
  ret i1 false
}
|}
      )
  | Wasi | Freestanding ->
      {|
define internal i1 @__va_stdout_isatty() {
entry:
  ret i1 false
}

define internal i1 @__va_stderr_isatty() {
entry:
  ret i1 false
}
|}

(* Panic color policy mirrors the driver's --color=auto: NO_COLOR
   (non-empty) wins, then CLICOLOR_FORCE (non-empty, not "0"), then
   CLICOLOR=0, then a missing/empty/dumb TERM, else stderr is a tty.
   The answer is cached; __va_start computes it before main so the
   stack-overflow handler only reads the cache. *)
(* Environment entries are NUL-terminated strings of unknown length:
   comparing a sought name against an entry must stop at the entry's
   NUL, never memcmp the full name length past a shorter entry. That
   out-of-bounds read segfaults when a short entry sits at the end
   of the initial stack page. [__va_env_prefix_eq] is the bounded
   compare every environment scan uses. *)
let color_fns (t : Target.t) =
  isatty_fn t
  ^ {|
define internal i1 @__va_env_prefix_eq(ptr %enventry, ptr %envname, i64 %envlen) {
entry:
  br label %envloop
envloop:
  %j = phi i64 [0, %entry], [%next, %envcont]
  %done = icmp uge i64 %j, %envlen
  br i1 %done, label %enveq, label %envbody
envbody:
  %ep = getelementptr i8, ptr %enventry, i64 %j
  %ec = load i8, ptr %ep
  %isnul = icmp eq i8 %ec, 0
  br i1 %isnul, label %envne, label %envname_cmp
envname_cmp:
  %np = getelementptr i8, ptr %envname, i64 %j
  %nc = load i8, ptr %np
  %diff = icmp ne i8 %ec, %nc
  br i1 %diff, label %envne, label %envcont
envcont:
  %next = add i64 %j, 1
  br label %envloop
enveq:
  ret i1 true
envne:
  ret i1 false
}

define internal ptr @__va_env_value(ptr %name, i64 %len) {
entry:
  %envp = load ptr, ptr @__va_envp
  %isnull = icmp eq ptr %envp, null
  br i1 %isnull, label %missing, label %scan
missing:
  ret ptr null
scan:
  br label %loop
loop:
  %i = phi i64 [0, %scan], [%next, %cont]
  %slot = getelementptr ptr, ptr %envp, i64 %i
  %enventry = load ptr, ptr %slot
  %done = icmp eq ptr %enventry, null
  br i1 %done, label %missing2, label %check
missing2:
  ret ptr null
check:
  %match = call i1 @__va_env_prefix_eq(ptr %enventry, ptr %name, i64 %len)
  br i1 %match, label %found, label %cont
cont:
  %next = add i64 %i, 1
  br label %loop
found:
  %val = getelementptr i8, ptr %enventry, i64 %len
  ret ptr %val
}

define internal i1 @__va_color_enabled() {
entry:
  %cache = load i32, ptr @__va_color_cache
  %known = icmp ne i32 %cache, -1
  br i1 %known, label %cached, label %no_color
cached:
  %on = icmp eq i32 %cache, 1
  ret i1 %on
no_color:
  %nc = call ptr @__va_env_value(ptr @__va_str_env_no_color, i64 9)
  %ncnull = icmp eq ptr %nc, null
  br i1 %ncnull, label %force, label %nc_check
nc_check:
  %nc0 = load i8, ptr %nc
  %ncempty = icmp eq i8 %nc0, 0
  br i1 %ncempty, label %force, label %color_off
force:
  %fc = call ptr @__va_env_value(ptr @__va_str_env_clicolor_force, i64 15)
  %fcnull = icmp eq ptr %fc, null
  br i1 %fcnull, label %clicolor, label %fc_check
fc_check:
  %fc0 = load i8, ptr %fc
  %fcempty = icmp eq i8 %fc0, 0
  br i1 %fcempty, label %clicolor, label %fc_zero
fc_zero:
  %fc1p = getelementptr i8, ptr %fc, i64 1
  %fc1 = load i8, ptr %fc1p
  %fcis0 = icmp eq i8 %fc0, 48
  %fcend = icmp eq i8 %fc1, 0
  %fciszero = and i1 %fcis0, %fcend
  br i1 %fciszero, label %clicolor, label %color_on
clicolor:
  %cc = call ptr @__va_env_value(ptr @__va_str_env_clicolor, i64 9)
  %ccnull = icmp eq ptr %cc, null
  br i1 %ccnull, label %term, label %cc_check
cc_check:
  %cc0 = load i8, ptr %cc
  %cc1p = getelementptr i8, ptr %cc, i64 1
  %cc1 = load i8, ptr %cc1p
  %ccis0 = icmp eq i8 %cc0, 48
  %ccend = icmp eq i8 %cc1, 0
  %cciszero = and i1 %ccis0, %ccend
  br i1 %cciszero, label %color_off, label %term
term:
  %tm = call ptr @__va_env_value(ptr @__va_str_env_term, i64 5)
  %tmnull = icmp eq ptr %tm, null
  br i1 %tmnull, label %color_off, label %tm_check
tm_check:
  %tm0 = load i8, ptr %tm
  %tmempty = icmp eq i8 %tm0, 0
  br i1 %tmempty, label %color_off, label %tm_dumb
tm_dumb:
  %dumbcmp = call i32 @__va_memcmp(ptr %tm, ptr @__va_str_dumb, i64 5)
  %isdumb = icmp eq i32 %dumbcmp, 0
  br i1 %isdumb, label %color_off, label %tty
tty:
  %istty = call i1 @__va_stderr_isatty()
  br i1 %istty, label %color_on, label %color_off
color_on:
  store i32 1, ptr @__va_color_cache
  ret i1 true
color_off:
  store i32 0, ptr @__va_color_cache
  ret i1 false
}

define internal void @__va_color_write(ptr %code, i64 %len) {
entry:
  %on = call i1 @__va_color_enabled()
  br i1 %on, label %go, label %done
go:
  call void @__va_write(ptr %code, i64 %len)
  br label %done
done:
  ret void
}

define void @__va_color_red() {
entry:
  call void @__va_color_write(ptr @__va_str_color_red, i64 7)
  ret void
}

define void @__va_color_bold() {
entry:
  call void @__va_color_write(ptr @__va_str_color_bold, i64 4)
  ret void
}

define void @__va_color_dim() {
entry:
  call void @__va_color_write(ptr @__va_str_color_dim, i64 4)
  ret void
}

define void @__va_color_reset() {
entry:
  call void @__va_color_write(ptr @__va_str_color_reset, i64 4)
  ret void
}

define void @__va_color_label(ptr %text, i64 %label_len, i64 %total_len) {
entry:
  call void @__va_color_red()
  call void @__va_write(ptr %text, i64 %label_len)
  call void @__va_color_reset()
  %rest = getelementptr i8, ptr %text, i64 %label_len
  %rest_len = sub i64 %total_len, %label_len
  call void @__va_write(ptr %rest, i64 %rest_len)
  ret void
}
|}

let emit ?(sanitize = []) (t : Target.t) =
  let bits = t.ptr_bits in
  let tls =
    if Llvm_emit_thread.is_linux_x86_64 t then "thread_local(localexec) "
    else ""
  in
  let debug_assert_body =
    match t.optimize with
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
      str_global "__va_str_main_error" "error: main returned an error\n";
      str_global "__va_str_backtrace" "\nstack backtrace:\n";
      str_global "__va_str_frame_prefix" "   ";
      str_global "__va_str_colon" ": ";
      str_global "__va_str_at" " at ";
      str_global "__va_str_assert" "assertion failed";
      str_global "__va_str_backtrace_env" "VA_BACKTRACE=";
      str_global "__va_str_color_red" "\027[1;31m";
      str_global "__va_str_color_bold" "\027[1m";
      str_global "__va_str_color_dim" "\027[2m";
      str_global "__va_str_color_reset" "\027[0m";
      str_global "__va_str_env_no_color" "NO_COLOR=";
      str_global "__va_str_env_clicolor_force" "CLICOLOR_FORCE=";
      str_global "__va_str_env_clicolor" "CLICOLOR=";
      str_global "__va_str_env_term" "TERM=";
      str_global "__va_str_env_spawn_fail_after" "VA_SPAWN_FAIL_AFTER=";
      str_global "__va_str_dumb" "dumb\000";
      str_global "__va_str_true" "true";
      str_global "__va_str_false" "false";
      str_global "__va_str_nan" "NaN";
      str_global "__va_str_inf" "inf";
      str_global "__va_str_ninf" "-inf";
      "@__va_color_cache = internal global i32 -1\n";
      Printf.sprintf "@__va_panic_flag = internal %sglobal i32 0\n" tls;
      Printf.sprintf "@__va_panic_msg = internal %sglobal ptr null\n" tls;
      Printf.sprintf "@__va_panic_msg_len = internal %sglobal i%d 0\n" tls bits;
      Printf.sprintf "@__va_panic_fn = internal %sglobal ptr null\n" tls;
      Printf.sprintf "@__va_panic_loc = internal %sglobal ptr null\n" tls;
      Printf.sprintf "@__va_panic_loc_len = internal %sglobal i%d 0\n" tls bits;
      "@__va_argc = internal global i64 0\n";
      "@__va_argv = internal global ptr null\n";
      "@__va_envp = internal global ptr null\n";
      "@__va_libc_fs = internal global i64 0\n";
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
      ^ "declare void @llvm.lifetime.start.p0(i64, ptr)\n"
      ^ "declare void @llvm.lifetime.end.p0(i64, ptr)\n"
      ^ "define internal i32 @__va_memcmp(ptr %a, ptr %b, i64 %n) nobuiltin {\n"
      ^ "entry:\n  br label %wloop\n"
      ^ "wloop:\n  %i = phi i64 [0, %entry], [%wnext, %winc]\n"
      ^ "  %wrem = sub i64 %n, %i\n" ^ "  %wdone = icmp ult i64 %wrem, 8\n"
      ^ "  br i1 %wdone, label %bloop, label %wbody\n"
      ^ "wbody:\n  %wap = getelementptr i8, ptr %a, i64 %i\n"
      ^ "  %wbp = getelementptr i8, ptr %b, i64 %i\n"
      ^ "  %wa = load i64, ptr %wap, align 1\n"
      ^ "  %wb = load i64, ptr %wbp, align 1\n"
      ^ "  %wdiff = icmp ne i64 %wa, %wb\n"
      ^ "  br i1 %wdiff, label %bloop, label %winc\n"
      ^ "winc:\n  %wnext = add i64 %i, 8\n  br label %wloop\n"
      ^ "bloop:\n  %j = phi i64 [%i, %wloop], [%i, %wbody], [%bnext, %binc]\n"
      ^ "  %bdone = icmp uge i64 %j, %n\n\
        \  br i1 %bdone, label %eq, label %bbody\n"
      ^ "bbody:\n  %pa = getelementptr i8, ptr %a, i64 %j\n"
      ^ "  %pb = getelementptr i8, ptr %b, i64 %j\n"
      ^ "  %ca = load i8, ptr %pa\n  %cb = load i8, ptr %pb\n"
      ^ "  %diff = icmp ne i8 %ca, %cb\n  br i1 %diff, label %ne, label %binc\n"
      ^ "binc:\n  %bnext = add i64 %j, 1\n  br label %bloop\n"
      ^ "eq:\n  ret i32 0\n"
      ^ "ne:\n  %ca32 = zext i8 %ca to i32\n  %cb32 = zext i8 %cb to i32\n"
      ^ "  %d = sub i32 %ca32, %cb32\n  ret i32 %d\n}\n";
      write_exit_fns t;
      color_fns t;
      Llvm_emit_runtime_fmt.emit t
        ~syscall:
          (Option.map
             (fun sys -> (sys.asm, sys.constraints, sys.write_nr, sys.wide))
             (syscall3 t));
      Llvm_emit_runtime_atomic.emit ();
      (if Target.uses_libc t then
         (* Libc provides the memory routines; declare the ones the
            runtime itself calls. *)
         "declare ptr @memcpy(ptr, ptr, i64)\n"
         ^ "declare ptr @memmove(ptr, ptr, i64)\n"
         ^ "declare ptr @memset(ptr, i32, i64)\n"
         ^ "declare i32 @memcmp(ptr, ptr, i64)\n"
         ^ Printf.sprintf
             "declare i%d @strlen(ptr)\n\
              declare ptr @strcpy(ptr, ptr)\n\
              declare ptr @strncpy(ptr, ptr, i%d)\n\
              declare ptr @strcat(ptr, ptr)\n\
              declare i32 @strcmp(ptr, ptr)\n\
              declare ptr @memchr(ptr, i32, i%d)\n"
             bits bits bits
       else
         Llvm_emit_runtime_mem.weak_mem_fns
         ^ Llvm_emit_runtime_mem.weak_str_fns bits);
      Llvm_emit_runtime_mem.alloc_fns ~sanitize t;
      Llvm_emit_runtime_mem.stack_guard_fns t;
      (if t.freestanding || t.os = Target.Freestanding then
         Llvm_emit_thread.emit_errno t
       else Llvm_emit_thread.emit t);
      (if t.freestanding || t.os = Target.Freestanding then
         Llvm_emit_runtime_host.emit_stubs t
       else Llvm_emit_runtime_host.emit t);
      Llvm_emit_runtime_cancel.emit t;
      Llvm_emit_runtime_tsan.emit ~sanitize t;
      Llvm_emit_runtime_vec.emit t;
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
  %%match = call i1 @__va_env_prefix_eq(ptr %%enventry, ptr @__va_str_backtrace_env, i64 13)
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

define internal void @__va_snapshot_frames() cold {
entry:
  %%depth = load i32, ptr @__va_frame_depth
  store i32 %%depth, ptr @__va_snap_depth
  br label %%loop
loop:
  %%i = phi i32 [0, %%entry], [%%next, %%body]
  %%done = icmp uge i32 %%i, %%depth
  br i1 %%done, label %%done_exit, label %%body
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
done_exit:
  ret void
}

define void @__va_set_panic_loc(ptr %%loc, i%d %%len) cold {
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

define i32 @__va_run_main(i64 %%argc, ptr %%argv, ptr %%envp) {
entry:
  store i64 %%argc, ptr @__va_argc
  store ptr %%argv, ptr @__va_argv
  store ptr %%envp, ptr @__va_envp
  %%color = call i1 @__va_color_enabled()
  %%status = call i32 @__va_main_entry()
  call void @__va_sanitize_leak_check()
  ret i32 %%status
}

define void @__va_start(i64 %%argc, ptr %%argv, ptr %%envp) {
entry:
  %%status = call i32 @__va_run_main(i64 %%argc, ptr %%argv, ptr %%envp)
  call void @__va_flush_libc(i32 %%status)
  call void @__va_exit(i32 %%status)
  ret void
}

|}
        bits bits bits bits bits bits bits bits bits bits bits bits bits bits
        bits
      ^ Printf.sprintf
          {|define void @__va_panic_print() cold {
entry:
  %%flush_status = call i32 @__va_host_stdout_flush()
  call void @__va_color_red()
  call void @__va_write(ptr @__va_str_panic_prefix, i%d 19)
  call void @__va_color_reset()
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
  br i1 %%show, label %%bt, label %%done_exit
bt:
  call void @__va_color_dim()
  call void @__va_write(ptr @__va_str_backtrace, i%d 18)
  call void @__va_color_reset()
  %%depth = load i32, ptr @__va_snap_depth
  %%limit = select i1 %%fullmode, i32 %%depth, i32 32
  br label %%loop
loop:
  %%i = phi i32 [0, %%bt], [%%next, %%body]
  %%done = icmp uge i32 %%i, %%limit
  %%past = icmp uge i32 %%i, %%depth
  %%stop = or i1 %%done, %%past
  br i1 %%stop, label %%done_exit, label %%body
body:
  %%rev = sub i32 %%depth, 1
  %%idx32 = sub i32 %%rev, %%i
  %%idx = sext i32 %%idx32 to i64
  call void @__va_color_dim()
  call void @__va_write(ptr @__va_str_frame_prefix, i%d 3)
  call void @__va_write_u32(i32 %%i)
  call void @__va_write(ptr @__va_str_colon, i%d 2)
  call void @__va_color_reset()
  %%slot = getelementptr [128 x ptr], ptr @__va_snap_frames, i64 0, i64 %%idx
  %%name = load ptr, ptr %%slot
  %%lslot = getelementptr [128 x i%d], ptr @__va_snap_lens, i64 0, i64 %%idx
  %%len = load i%d, ptr %%lslot
  call void @__va_write_str(ptr %%name, i%d %%len)
  call void @__va_write(ptr @__va_str_newline, i%d 1)
  %%next = add i32 %%i, 1
  br label %%loop
done_exit:
  ret void
}

define void @__va_panic_print_exit() cold noreturn {
entry:
  call void @__va_panic_print()
  call void @__va_exit(i32 101)
  ret void
}

define void @__va_panic_set(ptr %%msg, i%d %%msglen, ptr %%fn, i%d %%fnlen) cold {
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
