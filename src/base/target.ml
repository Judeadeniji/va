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
  link_static : bool;
  cpu : string option;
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

(* Selecting a C ABI is the libc opt-in: gnu/musl link that libc on
   Linux, msvc links the UCRT on Windows. [Abi_none] links no libc on
   every OS, and a freestanding build never links one. *)
let uses_libc (t : t) =
  if t.freestanding then false
  else
    match (t.os, t.abi) with
    | Linux, (Gnu | Musl) | Windows, Msvc -> true
    | Linux, (Msvc | Abi_none)
    | Windows, (Gnu | Musl | Abi_none)
    | (Macos | Freebsd | Wasi | Freestanding), _ ->
        false

let valid_abi os abi =
  match (os, abi) with
  | Linux, (Gnu | Musl | Abi_none) | Windows, (Msvc | Abi_none) -> true
  | Linux, Msvc | Windows, (Gnu | Musl) -> false
  | (Macos | Freebsd | Wasi | Freestanding), Abi_none -> true
  | (Macos | Freebsd | Wasi | Freestanding), (Gnu | Musl | Msvc) -> false

(* Human linkage summary. [none] means no libc; it does not by itself
   mean static: macOS and Windows still link their OS interface
   dynamically. *)
let linkage (t : t) =
  match (t.os, t.abi) with
  | Linux, Abi_none -> "static, no libc, direct syscalls"
  | Linux, Gnu ->
      if t.link_static then "static glibc (libc opt-in)"
      else "dynamic glibc (libc opt-in)"
  | Linux, Musl ->
      if t.link_static then "static musl libc (libc opt-in)"
      else "dynamic musl libc (libc opt-in)"
  | Linux, Msvc -> "invalid: msvc is a Windows ABI"
  | Macos, Abi_none -> "dynamic libSystem only (OS interface, no libc opt-in)"
  | Windows, Abi_none -> "dynamic kernel32 only, no CRT"
  | Windows, Msvc ->
      "dynamic UCRT (CRT opt-in, unverified without a Windows SDK)"
  | Windows, (Gnu | Musl) -> "invalid: gnu/musl are Linux ABIs"
  | Freebsd, Abi_none -> "static, no libc, direct syscalls"
  | Wasi, Abi_none -> "wasm module, no libc"
  | Freestanding, Abi_none -> "freestanding, no libc, no hosted runtime"
  | (Macos | Freebsd | Wasi | Freestanding), (Gnu | Musl | Msvc) ->
      "invalid ABI for this OS"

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
    link_static = false;
    cpu = None;
  }

(* Parse keeping whether the ABI was written: precedence needs to
   tell [--target x86_64-linux] (ABI unspecified) apart from
   [--target x86_64-linux-none] (ABI explicitly none). *)
let parse_partial s =
  match String.split_on_char '-' s with
  | [ arch_s; os_s ] -> (
      match (arch_of_string arch_s, os_of_string os_s) with
      | Some arch, Some os -> Some (arch, os, None)
      | _ -> None)
  | [ arch_s; os_s; abi_s ] -> (
      match (arch_of_string arch_s, os_of_string os_s, abi_of_string abi_s) with
      | Some arch, Some os, Some abi -> Some (arch, os, Some abi)
      | _ -> None)
  | _ -> None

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
    link_static = false;
    cpu = None;
  }

let show t =
  Printf.sprintf "%s/%s %ib%s%s" (target_name t)
    (optimize_to_string t.optimize)
    t.ptr_bits
    (if t.freestanding then " freestanding" else "")
    (match t.cpu with Some cpu -> " cpu=" ^ cpu | None -> "")

(* Widest native vector register in bits for the target as
   configured. The default is the portable baseline the code
   generator emits for without [--cpu]: SSE2 on x86_64 and NEON on
   aarch64 are 128-bit; the other targets scalarize vectors
   (wasm32 has no SIMD128 feature enabled, riscv64 no V, arm and
   x86 no baseline vector unit), so they report 0. The x86-64
   microarchitecture levels whose vector width is fixed by the
   level report that width; any other [--cpu] name, [native]
   included, keeps the baseline fact, because the exact host width
   is not a target fact this pure module can know. Wider vectors
   still compile everywhere by legalization; this fact only lets
   programs branch on what is native. *)
let simd_bits t =
  match (t.arch, t.cpu) with
  | X86_64, Some "x86-64-v3" -> 256
  | X86_64, Some "x86-64-v4" -> 512
  | X86_64, _ | Aarch64, _ -> 128
  | (Riscv64 | X86 | Arm | Wasm32), _ -> 0

(* CPU feature facts for the float hardware intrinsics (decision
   0098), separate from the architecture fact: what the declared
   target guarantees an instruction for, so the intrinsic never
   lowers to a libm call. Only CPU levels VA knows set them, plus
   the architecture baselines (aarch64 has both, wasm32 has the
   rounding instructions but no scalar fused multiply-add). Any
   other [--cpu] name, [native] included, keeps the baseline
   facts, matching [simd_bits]: the exact host feature set is not
   a target fact. The default x86_64 build therefore requires no
   FMA CPU; [x86-64-v2] adds SSE4.1 rounding and [x86-64-v3] and
   [x86-64-v4] add FMA. *)
let cpu_has_fma t =
  match (t.arch, t.cpu) with
  | Aarch64, _ -> true
  | X86_64, Some ("x86-64-v3" | "x86-64-v4") -> true
  | X86_64, _ | Riscv64, _ | X86, _ | Arm, _ | Wasm32, _ -> false

let cpu_has_fp_round t =
  match (t.arch, t.cpu) with
  | Aarch64, _ | Wasm32, _ -> true
  | X86_64, Some ("x86-64-v2" | "x86-64-v3" | "x86-64-v4") -> true
  | X86_64, _ | Riscv64, _ | X86, _ | Arm, _ -> false

let builtin_facts t =
  Printf.sprintf
    "os: %s\n\
     arch: %s\n\
     abi: %s\n\
     endian: %s\n\
     ptr_bits: %d\n\
     simd_bits: %d\n\
     cpu_has_fma: %b\n\
     cpu_has_fp_round: %b\n\
     optimize: %s\n\
     compiler_version: %s\n\
     target_name: %s\n"
    (os_to_string t.os) (arch_to_string t.arch) (abi_to_string t.abi)
    (endian_to_string t.endian)
    t.ptr_bits (simd_bits t) (cpu_has_fma t) (cpu_has_fp_round t)
    (optimize_to_string t.optimize)
    compiler_version (target_name t)
