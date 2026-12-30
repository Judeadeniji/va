open Va_mir

(** C ABI classification for extern boundaries (D-FUN-8, D-SYS). SysV x86_64
    eightbyte classification, AAPCS64 HFA/indirect rules, and Win64 aggregate
    rules. Pure classification; emission helpers live in the call/thunk
    emitters. *)

type arg_class =
  | Direct of string list
      (** Coercion LLVM types passed in registers (one or two eightbytes, HFA
          array, or a scalar). *)
  | Indirect
      (** Passed by reference to a caller copy: [byval] on SysV, plain pointer
          on AAPCS64/Win64. *)
  | Sret  (** Return only: hidden first pointer argument with [sret]. *)

val classify_arg : Llvm_emit_type.ctx -> Mir.ty -> arg_class
val classify_ret : Llvm_emit_type.ctx -> Mir.ty -> arg_class

val ext_attr : Mir.ty -> string
(** [signext]/[zeroext] attribute text (with leading space) for bool/small-int
    boundary extension, or empty. *)

val scalar_ll : Llvm_emit_type.ctx -> Mir.ty -> string
(** Boundary LLVM type for a scalar: bool is [i8] (C [_Bool]). *)

val is_aggregate : Llvm_emit_type.ctx -> Mir.ty -> bool

val param_decl_texts : Llvm_emit_type.ctx -> Mir.ty list -> string list
(** Declaration parameter texts including sret handling is the caller's job;
    this covers ordinary parameters only. *)

val ret_decl_text : Llvm_emit_type.ctx -> Mir.ty -> string
val byval_attr : Llvm_emit_type.ctx -> Mir.ty -> string
val param_type_texts : Llvm_emit_type.ctx -> Mir.ty list -> string list

val is_large_internal : Llvm_emit_type.ctx -> Mir.ty -> bool
(** Internal convention: aggregates over 16 bytes pass by pointer to a
    caller-owned copy ([noalias readonly]) and return through a caller slot
    ([noalias sret]). Vectors up to 64 bytes are exempt and pass and return as
    first-class vector values; wider vectors take the caller-copy path. Copy
    semantics hold at every size. *)

val is_two_word : Mir.ty -> bool
(** Slice and [str] descriptors, which travel internally as separate pointer and
    length parameter pieces. Memory layout and the C boundary are unchanged. *)

val internal_param_tys : Llvm_emit_type.ctx -> Mir.ty -> string list
(** Internal parameter LLVM types for one VA parameter: one entry, or pointer
    and length pieces for a two-word descriptor. *)

val internal_param_ty : Llvm_emit_type.ctx -> Mir.ty -> string
val internal_ret_ty : Llvm_emit_type.ctx -> Mir.ty -> string
val internal_params_text : Llvm_emit_type.ctx -> Mir.ty list -> Mir.ty -> string
