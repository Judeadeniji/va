(** Compile target description. Pure data; no host probing and no I/O.

    The [abi] fact names the C ABI a program opted into, if any. The default is
    no C ABI on every OS, Windows included: a default Windows build uses the
    [kernel32] OS interface and links no CRT. Selecting [Msvc] is the explicit
    CRT opt-in. Nothing links a C library by default. *)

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
      (** [--cpu] selection passed to the LLVM tools; [None] is the portable
          baseline for the architecture. [native] and microarchitecture levels
          such as [x86-64-v3] are explicit opt-ins, never defaults, because the
          binary then requires that CPU. *)
}

val compiler_version : string

val simd_bits : t -> int
(** Widest native vector register in bits for the target as configured; 0 when
    the target has no baseline vector unit and vectors scalarize. *)

val cpu_has_fma : t -> bool
(** Whether the declared target guarantees a fused multiply-add instruction, so
    [@fma] lowers without a libm call (decision 0098). Architecture baseline or
    known CPU level only; [native] does not set it. *)

val cpu_has_fp_round : t -> bool
(** Whether the declared target guarantees float rounding instructions, so
    [@ceil]/[@floor]/[@trunc]/[@rint] lower without a libm call. *)

val all_os : os list
val all_arch : arch list
val all_abi : abi list
val is_unix : os -> bool
val entry_symbol : t -> string
val default_abi : os -> abi

(** Selecting a C ABI is the libc opt-in: [Gnu]/[Musl] on Linux and [Msvc] on
    Windows link that C library; [Abi_none] links no libc, and a freestanding
    target never links one. *)

val uses_libc : t -> bool
val valid_abi : os -> abi -> bool

(** Human linkage summary for [va env]. [Abi_none] means no libc, not always
    static: macOS links libSystem and Windows kernel32 dynamically as their OS
    interfaces. *)

val linkage : t -> string

(** Canonical LLVM target triple for this target. *)

val triple : t -> string
val os_to_string : os -> string
val arch_to_string : arch -> string
val abi_to_string : abi -> string
val endian_to_string : endian -> string
val optimize_to_string : optimize -> string

(** Canonical VA target name, [<arch>-<os>-<abi>]. *)

val target_name : t -> string
val make : arch:arch -> os:os -> abi:abi -> t

(** [parse "<arch>-<os>"] uses the default ABI for the OS;
    [parse "<arch>-<os>-<abi>"] selects one explicitly. Both return a debug,
    non-freestanding target. *)

val parse : string -> t option

(** Like [parse], but reports whether the ABI was written, so target precedence
    can tell an unspecified ABI from an explicit [none]. *)

val parse_partial : string -> (arch * os * abi option) option
val default : t
val show : t -> string

(** The [builtin] facts for this target, one [name: value] per line. This is
    exactly what [va dump --builtin] prints. *)

val builtin_facts : t -> string
