(** Compile target description. Pure data; no host probing and no I/O. *)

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

val all_os : os list
val all_arch : arch list
val is_unix : os -> bool
val entry_symbol : os -> string

(** Canonical LLVM target triple for this target. *)

val triple : t -> string
val os_to_string : os -> string
val arch_to_string : arch -> string
val mode_to_string : mode -> string

(** [parse "<arch>-<os>"] returns a debug, non-freestanding target. *)

val parse : string -> t option
val default : t
val show : t -> string
