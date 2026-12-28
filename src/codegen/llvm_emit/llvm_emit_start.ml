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
      Target.Freestanding )
  | Target.Wasm32, (Target.Linux | Target.Macos | Target.Freebsd)
  | Target.X86, Target.Macos
  | Target.Arm, Target.Macos
  | Target.Riscv64, Target.Macos
  | Target.Wasm32, (Target.Windows | Target.Freestanding) ->
      None

let unix_entry (sys : syscall) =
  if sys.wide then
    Printf.sprintf
      "define void @_start() {\n\
       entry:\n\
      \  %%status = call i32 @__va_main_entry()\n\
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
      \  %%ignored = call i32 asm sideeffect %S, %S(i32 %d, i32 %%status)\n\
      \  ret void\n\
       }\n"
      sys.asm sys.constraints sys.nr

let windows_entry () =
  Printf.sprintf
    "declare void @ExitProcess(i32)\n\n\
     define void @%s() {\n\
     entry:\n\
    \  %%status = call i32 @__va_main_entry()\n\
    \  %%ignored = call i32 @ExitProcess(i32 %%status)\n\
    \  ret void\n\
     }\n"
    (Target.entry_symbol Target.Windows)

let trap_entry () =
  Printf.sprintf
    "declare void @llvm.trap()\n\n\
     define void @%s() {\n\
     entry:\n\
    \  %%status = call i32 @__va_main_entry()\n\
    \  call void @llvm.trap()\n\
    \  ret void\n\
     }\n"
    (Target.entry_symbol Target.Freestanding)

let emit (t : Target.t) =
  match t.os with
  | Target.Windows -> windows_entry ()
  | Target.Freestanding -> trap_entry ()
  | Target.Linux | Target.Macos | Target.Freebsd -> (
      match unix_syscall t with
      | Some sys -> unix_entry sys
      | None -> trap_entry ())
