type os = Linux | Macos | Windows | Freebsd | Freestanding
type arch = X86_64 | Aarch64 | Riscv64 | X86 | Arm | Wasm32
type endian = Little | Big
type mode = Debug | Release_safe | Release_fast | Release_small

type t = {
  os : os;
  arch : arch;
  endian : endian;
  ptr_bits : int;
  mode : mode;
  freestanding : bool;
}

let os_to_string = function
  | Linux -> "linux"
  | Macos -> "macos"
  | Windows -> "windows"
  | Freebsd -> "freebsd"
  | Freestanding -> "freestanding"

let arch_to_string = function
  | X86_64 -> "x86_64"
  | Aarch64 -> "aarch64"
  | Riscv64 -> "riscv64"
  | X86 -> "x86"
  | Arm -> "arm"
  | Wasm32 -> "wasm32"

let mode_to_string = function
  | Debug -> "debug"
  | Release_safe -> "release_safe"
  | Release_fast -> "release_fast"
  | Release_small -> "release_small"

let default =
  {
    os = Linux;
    arch = X86_64;
    endian = Little;
    ptr_bits = 64;
    mode = Debug;
    freestanding = false;
  }

let show t =
  Printf.sprintf "%s-%s/%s %ib%s" (arch_to_string t.arch) (os_to_string t.os)
    (mode_to_string t.mode) t.ptr_bits
    (if t.freestanding then " freestanding" else "")
