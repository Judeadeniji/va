open Va_base

type syscall = { asm : string; constraints : string; nr : int; wide : bool }

let unix_syscall (t : Target.t) : syscall option =
  match (t.arch, t.os) with
  | Target.X86_64, Target.Linux ->
      Some
        {
          asm = "syscall";
          constraints = "={rax},{rax},{rdi},~{rcx},~{r11},~{memory}";
          nr = 60;
          wide = true;
        }
  | Target.X86_64, Target.Freebsd ->
      Some
        {
          asm = "syscall";
          constraints = "={rax},{rax},{rdi},~{rcx},~{r11},~{memory}";
          nr = 1;
          wide = true;
        }
  | Target.X86_64, Target.Macos ->
      Some
        {
          asm = "syscall";
          constraints = "={rax},{rax},{rdi},~{rcx},~{r11},~{memory}";
          nr = 0x2000001;
          wide = true;
        }
  | Target.Aarch64, Target.Linux ->
      Some
        {
          asm = "svc #0";
          constraints = "={x0},{x8},{x0},~{memory}";
          nr = 93;
          wide = true;
        }
  | Target.Aarch64, Target.Freebsd ->
      Some
        {
          asm = "svc #0";
          constraints = "={x0},{x8},{x0},~{memory}";
          nr = 1;
          wide = true;
        }
  | Target.Aarch64, Target.Macos ->
      Some
        {
          asm = "svc #0x80";
          constraints = "={x0},{x16},{x0},~{memory}";
          nr = 1;
          wide = true;
        }
  | Target.Riscv64, Target.Linux ->
      Some
        {
          asm = "ecall";
          constraints = "={a0},{a7},{a0},~{memory}";
          nr = 93;
          wide = true;
        }
  | Target.Riscv64, Target.Freebsd ->
      Some
        {
          asm = "ecall";
          constraints = "={a0},{a7},{a0},~{memory}";
          nr = 1;
          wide = true;
        }
  | Target.X86, Target.Linux ->
      Some
        {
          asm = "int $$0x80";
          constraints = "={eax},{eax},{ebx},~{memory}";
          nr = 1;
          wide = false;
        }
  | Target.X86, Target.Freebsd ->
      Some
        {
          asm = "int $$0x80";
          constraints = "={eax},{eax},{ebx},~{memory}";
          nr = 1;
          wide = false;
        }
  | Target.Arm, Target.Linux ->
      Some
        {
          asm = "svc #0";
          constraints = "={r0},{r7},{r0},~{memory}";
          nr = 1;
          wide = false;
        }
  | Target.Arm, Target.Freebsd ->
      Some
        {
          asm = "svc #0";
          constraints = "={r0},{r7},{r0},~{memory}";
          nr = 1;
          wide = false;
        }
  | ( (Target.X86_64 | Target.Aarch64 | Target.Riscv64 | Target.X86 | Target.Arm),
      Target.Windows )
  | ( (Target.X86_64 | Target.Aarch64 | Target.Riscv64 | Target.X86 | Target.Arm),
      (Target.Wasi | Target.Freestanding) )
  | Target.Wasm32, (Target.Linux | Target.Macos | Target.Freebsd)
  | Target.X86, Target.Macos
  | Target.Arm, Target.Macos
  | Target.Riscv64, Target.Macos
  | Target.Wasm32, (Target.Windows | Target.Wasi | Target.Freestanding) ->
      None

let unix_entry (sys : syscall) =
  if sys.wide then
    Printf.sprintf
      "define void @_start() {\n\
       entry:\n\
      \  %%status = call i32 @__va_main_entry()\n\
      \  call void @__va_flush_libc(i32 %%status)\n\
      \  %%code = sext i32 %%status to i64\n\
      \  %%ignored = call i64 asm sideeffect %S, %S(i64 %d, i64 %%code)\n\
      \  ret void\n\
       }\n"
      sys.asm sys.constraints sys.nr
  else
    Printf.sprintf
      "define void @_start() {\n\
       entry:\n\
      \  %%status = call i32 @__va_main_entry()\n\
      \  call void @__va_flush_libc(i32 %%status)\n\
      \  %%ignored = call i32 asm sideeffect %S, %S(i32 %d, i32 %%status)\n\
      \  ret void\n\
       }\n"
      sys.asm sys.constraints sys.nr

let windows_entry (t : Target.t) =
  Printf.sprintf
    "define void @%s() {\n\
     entry:\n\
    \  %%status = call i32 @__va_main_entry()\n\
    \  call void @__va_flush_libc(i32 %%status)\n\
    \  call void @ExitProcess(i32 %%status)\n\
    \  ret void\n\
     }\n"
    (Target.entry_symbol t)

let trap_entry (t : Target.t) =
  Printf.sprintf
    "define void @%s() {\n\
     entry:\n\
    \  %%status = call i32 @__va_main_entry()\n\
    \  call void @__va_flush_libc(i32 %%status)\n\
    \  call void @llvm.trap()\n\
    \  ret void\n\
     }\n"
    (Target.entry_symbol t)

let capture_entry (t : Target.t) =
  match (t.arch, t.os) with
  | Target.X86_64, Target.Linux ->
      Some
        "define void @_start() naked {\n\
         entry:\n\
        \  call void asm sideeffect \"mov (%rsp), %rdi\\0A\\09lea 8(%rsp), \
         %rsi\\0A\\09lea 16(%rsp,%rdi,8), %rdx\\0A\\09push %rdi\\0A\\09push \
         %rsi\\0A\\09push %rdx\\0A\\09mov $$158, %eax\\0A\\09mov $$4099, \
         %edi\\0A\\09lea __va_libc_fs(%rip), %rsi\\0A\\09syscall\\0A\\09lea \
         __va_tls_main+65536(%rip), %rsi\\0A\\09mov $$4098, %edi\\0A\\09mov \
         $$158, %eax\\0A\\09syscall\\0A\\09mov %rsi, %fs:0\\0A\\09pop \
         %rdx\\0A\\09pop %rsi\\0A\\09pop %rdi\\0A\\09and $$-16, \
         %rsp\\0A\\09call __va_start\\0A\\09ud2\", \
         \"~{memory},~{dirflag},~{fpsr},~{flags},~{rax},~{rcx},~{r11}\"()\n\
        \  ret void\n\
         }\n"
  | Target.X86_64, Target.Freebsd ->
      Some
        "define void @_start() naked {\n\
         entry:\n\
        \  call void asm sideeffect \"mov (%rsp), %rdi\\0A\\09lea 8(%rsp), \
         %rsi\\0A\\09lea 16(%rsp,%rdi,8), %rdx\\0A\\09and $$-16, \
         %rsp\\0A\\09call __va_start\\0A\\09ud2\", \
         \"~{memory},~{dirflag},~{fpsr},~{flags}\"()\n\
        \  ret void\n\
         }\n"
  | Target.Aarch64, Target.Linux ->
      Some
        "define void @_start() naked {\n\
         entry:\n\
        \  call void asm sideeffect \"ldr x0, [sp]\\0A\\09add x1, sp, \
         #8\\0A\\09add x2, x1, x0, lsl #3\\0A\\09add x2, x2, #8\\0A\\09adrp \
         x3, __va_tls_main\\0A\\09add x3, x3, :lo12:__va_tls_main\\0A\\09add \
         x3, x3, #65536\\0A\\09msr tpidr_el0, x3\\0A\\09bl \
         __va_start\\0A\\09brk #0\", \"~{memory}\"()\n\
        \  ret void\n\
         }\n"
  | Target.Aarch64, Target.Freebsd ->
      Some
        "define void @_start() naked {\n\
         entry:\n\
        \  call void asm sideeffect \"ldr x0, [sp]\\0A\\09add x1, sp, \
         #8\\0A\\09add x2, x1, x0, lsl #3\\0A\\09add x2, x2, #8\\0A\\09bl \
         __va_start\\0A\\09brk #0\", \"~{memory}\"()\n\
        \  ret void\n\
         }\n"
  | _ -> None

(* Freestanding entry: no hosted runtime, no libc flush. Where the
   architecture has a known exit syscall shape, main's return value
   exits through it so a freestanding binary run on a host terminates
   with its status instead of trapping; elsewhere it traps. *)
let freestanding_entry (t : Target.t) =
  let sys = unix_syscall { t with os = Target.Linux } in
  match sys with
  | None -> trap_entry t
  | Some sys ->
      if sys.wide then
        Printf.sprintf
          "define void @%s() {\n\
           entry:\n\
          \  %%status = call i32 @__va_main_entry()\n\
          \  %%code = sext i32 %%status to i64\n\
          \  %%ignored = call i64 asm sideeffect %S, %S(i64 %d, i64 %%code)\n\
          \  call void @llvm.trap()\n\
          \  ret void\n\
           }\n"
          (Target.entry_symbol t) sys.asm sys.constraints sys.nr
      else
        Printf.sprintf
          "define void @%s() {\n\
           entry:\n\
          \  %%status = call i32 @__va_main_entry()\n\
          \  %%ignored = call i32 asm sideeffect %S, %S(i32 %d, i32 %%status)\n\
          \  call void @llvm.trap()\n\
          \  ret void\n\
           }\n"
          (Target.entry_symbol t) sys.asm sys.constraints sys.nr

(* Linux libc opt-in (gnu/musl): the C runtime startup owns [_start]
   and calls [main] after libc initialization, so VA provides [main]
   as a shim into the ordinary entry path and returns the status to
   the CRT, which flushes stdio and runs exit handlers. The VA
   program's own [main] is emitted as [va.main] on these targets. *)
let libc_entry =
  "define i32 @main(i32 %argc, ptr %argv, ptr %envp) {\n\
   entry:\n\
  \  %wide = sext i32 %argc to i64\n\
  \  %status = call i32 @__va_run_main(i64 %wide, ptr %argv, ptr %envp)\n\
  \  %flush_status = call i32 @__va_host_stdout_flush()\n\
  \  ret i32 %status\n\
   }\n"

(* The capture entries name runtime symbols inside inline asm, where
   LLVM cannot see the reference. Without [llvm.compiler.used] the
   release optimizer's global DCE deletes definitions it thinks are
   unused and the asm is left naming missing symbols. Only symbols
   with a definition on this target may be listed. *)
let compiler_used (t : Target.t) =
  let symbols =
    match (t.arch, t.os) with
    | Target.X86_64, Target.Linux ->
        [ "__va_libc_fs"; "__va_tls_main"; "__va_start" ]
    | Target.Aarch64, Target.Linux -> [ "__va_tls_main"; "__va_start" ]
    | Target.X86_64, Target.Freebsd | Target.Aarch64, Target.Freebsd ->
        [ "__va_start" ]
    | _ -> []
  in
  match symbols with
  | [] -> ""
  | _ ->
      Printf.sprintf
        "@llvm.compiler.used = appending global [%d x ptr] [%s], section \
         \"llvm.metadata\"\n"
        (List.length symbols)
        (String.concat ", " (List.map (fun s -> "ptr @" ^ s) symbols))

let emit (t : Target.t) =
  if t.os = Target.Linux && Target.uses_libc t && not t.freestanding then
    libc_entry
  else if t.freestanding || t.os = Target.Freestanding then freestanding_entry t
  else
    match capture_entry t with
    | Some entry -> compiler_used t ^ entry
    | None -> (
        match t.os with
        | Target.Windows -> windows_entry t
        | Target.Wasi -> trap_entry t
        | Target.Freestanding -> freestanding_entry t
        | Target.Linux | Target.Macos | Target.Freebsd -> (
            match unix_syscall t with
            | Some sys -> unix_entry sys
            | None -> trap_entry t))
