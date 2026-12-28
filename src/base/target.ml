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

let all_os = [ Linux; Macos; Windows; Freebsd; Freestanding ]
let all_arch = [ X86_64; Aarch64; Riscv64; X86; Arm; Wasm32 ]

let is_unix = function
  | Linux | Macos | Freebsd -> true
  | Windows | Freestanding -> false

let entry_symbol = function
  | Windows -> "WinMainCRTStartup"
  | Linux | Macos | Freebsd | Freestanding -> "_start"

let triple (t : t) =
  let arch =
    match t.arch with
    | X86_64 -> "x86_64"
    | Aarch64 -> "aarch64"
    | Riscv64 -> "riscv64"
    | X86 -> "i686"
    | Arm -> "armv7"
    | Wasm32 -> "wasm32"
  in
  let os =
    match t.os with
    | Linux -> "unknown-linux-gnu"
    | Macos -> "apple-macosx"
    | Windows -> "pc-windows-msvc"
    | Freebsd -> "unknown-freebsd"
    | Freestanding -> "unknown-none"
  in
  arch ^ "-" ^ os

let os_to_string = function
  | Linux -> "linux"
  | Macos -> "macos"
  | Windows -> "windows"
  | Freebsd -> "freebsd"
  | Freestanding -> "freestanding"

let arch_of_string = function
  | "x86_64" | "amd64" -> Some X86_64
  | "aarch64" | "arm64" -> Some Aarch64
  | "riscv64" -> Some Riscv64
  | "x86" | "i386" | "i686" -> Some X86
  | "arm" | "armv7" -> Some Arm
  | "wasm32" -> Some Wasm32
  | _ -> None

let os_of_string = function
  | "linux" -> Some Linux
  | "macos" | "darwin" -> Some Macos
  | "windows" | "win32" -> Some Windows
  | "freebsd" -> Some Freebsd
  | "freestanding" -> Some Freestanding
  | _ -> None

let ptr_bits = function
  | X86_64 | Aarch64 | Riscv64 -> 64
  | X86 | Arm | Wasm32 -> 32

let endian_of_arch = function
  | X86_64 | Aarch64 | Riscv64 | X86 | Arm | Wasm32 -> Little

let parse s =
  match String.split_on_char '-' s with
  | arch_s :: os_s :: _ -> (
      match (arch_of_string arch_s, os_of_string os_s) with
      | Some arch, Some os ->
          Some
            {
              os;
              arch;
              endian = endian_of_arch arch;
              ptr_bits = ptr_bits arch;
              mode = Debug;
              freestanding = false;
            }
      | _ -> None)
  | _ -> None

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
