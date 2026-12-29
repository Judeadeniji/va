type os = Linux | Macos | Windows | Freebsd | Wasi | Freestanding
type arch = X86_64 | Aarch64 | Riscv64 | X86 | Arm | Wasm32
type abi = Gnu | Musl | Msvc | Abi_none
type endian = Little | Big
type optimize = Debug | Release_safe | Release_fast | Release_small

type t = {
  os : os;
  arch : arch;
  abi : abi;
  endian : endian;
  ptr_bits : int;
  optimize : optimize;
  freestanding : bool;
}

let compiler_version = "0.1.0"
let all_os = [ Linux; Macos; Windows; Freebsd; Wasi; Freestanding ]
let all_arch = [ X86_64; Aarch64; Riscv64; X86; Arm; Wasm32 ]
let all_abi = [ Gnu; Musl; Msvc; Abi_none ]

let is_unix = function
  | Linux | Macos | Freebsd -> true
  | Windows | Wasi | Freestanding -> false

let entry_symbol (t : t) =
  match (t.os, t.abi) with
  | Windows, Msvc -> "WinMainCRTStartup"
  | Windows, (Gnu | Musl | Abi_none) -> "va_start"
  | (Linux | Macos | Freebsd | Wasi | Freestanding), _ -> "_start"

let default_abi = function
  | Windows | Linux | Macos | Freebsd | Wasi | Freestanding -> Abi_none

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
    match (t.os, t.abi) with
    | Linux, Gnu -> "unknown-linux-gnu"
    | Linux, Musl -> "unknown-linux-musl"
    | Linux, (Msvc | Abi_none) -> "unknown-linux"
    | Macos, _ -> "apple-macosx"
    | Windows, Msvc -> "pc-windows-msvc"
    | Windows, (Gnu | Musl | Abi_none) -> "pc-windows"
    | Freebsd, _ -> "unknown-freebsd"
    | Wasi, _ -> "unknown-wasi"
    | Freestanding, _ -> "unknown-none"
  in
  arch ^ "-" ^ os

let os_to_string = function
  | Linux -> "linux"
  | Macos -> "macos"
  | Windows -> "windows"
  | Freebsd -> "freebsd"
  | Wasi -> "wasi"
  | Freestanding -> "freestanding"

let arch_to_string = function
  | X86_64 -> "x86_64"
  | Aarch64 -> "aarch64"
  | Riscv64 -> "riscv64"
  | X86 -> "x86"
  | Arm -> "arm"
  | Wasm32 -> "wasm32"

let abi_to_string = function
  | Gnu -> "gnu"
  | Musl -> "musl"
  | Msvc -> "msvc"
  | Abi_none -> "none"

let endian_to_string = function Little -> "little" | Big -> "big"

let optimize_to_string = function
  | Debug -> "debug"
  | Release_safe -> "release_safe"
  | Release_fast -> "release_fast"
  | Release_small -> "release_small"

let target_name t =
  arch_to_string t.arch ^ "-" ^ os_to_string t.os ^ "-" ^ abi_to_string t.abi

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
  | "wasi" -> Some Wasi
  | "freestanding" -> Some Freestanding
  | _ -> None

let abi_of_string = function
  | "gnu" -> Some Gnu
  | "musl" -> Some Musl
  | "msvc" -> Some Msvc
  | "none" -> Some Abi_none
  | _ -> None

let ptr_bits = function
  | X86_64 | Aarch64 | Riscv64 -> 64
  | X86 | Arm | Wasm32 -> 32

let endian_of_arch = function
  | X86_64 | Aarch64 | Riscv64 | X86 | Arm | Wasm32 -> Little

let make ~arch ~os ~abi =
  {
    os;
    arch;
    abi;
    endian = endian_of_arch arch;
    ptr_bits = ptr_bits arch;
    optimize = Debug;
    freestanding = false;
  }

let parse s =
  match String.split_on_char '-' s with
  | [ arch_s; os_s ] -> (
      match (arch_of_string arch_s, os_of_string os_s) with
      | Some arch, Some os -> Some (make ~arch ~os ~abi:(default_abi os))
      | _ -> None)
  | [ arch_s; os_s; abi_s ] -> (
      match (arch_of_string arch_s, os_of_string os_s, abi_of_string abi_s) with
      | Some arch, Some os, Some abi -> Some (make ~arch ~os ~abi)
      | _ -> None)
  | _ -> None

let default =
  {
    os = Linux;
    arch = X86_64;
    abi = Abi_none;
    endian = Little;
    ptr_bits = 64;
    optimize = Debug;
    freestanding = false;
  }

let show t =
  Printf.sprintf "%s/%s %ib%s" (target_name t)
    (optimize_to_string t.optimize)
    t.ptr_bits
    (if t.freestanding then " freestanding" else "")

let builtin_facts t =
  Printf.sprintf
    "os: %s\n\
     arch: %s\n\
     abi: %s\n\
     endian: %s\n\
     ptr_bits: %d\n\
     optimize: %s\n\
     compiler_version: %s\n\
     target_name: %s\n"
    (os_to_string t.os) (arch_to_string t.arch) (abi_to_string t.abi)
    (endian_to_string t.endian)
    t.ptr_bits
    (optimize_to_string t.optimize)
    compiler_version (target_name t)
