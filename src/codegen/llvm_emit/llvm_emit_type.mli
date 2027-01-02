open Va_hir
open Va_mir

(** MIR/HIR type -> LLVM type layout (Phase 4, D-CMP-3). Pure. *)

type ctx = {
  target : Va_base.Target.t;
  decls : Mir.type_decl list;
  mc : Hir.must_consume_decl list;
}

val make : target:Va_base.Target.t -> Mir.module_ -> ctx
val ptr_bits : ctx -> int
val is_niche_optional : ctx -> Mir.ty -> bool
val llvm_ty : ctx -> Mir.ty -> string

val zero : ctx -> Mir.ty -> string
(** LLVM zero constant text for the type ([zeroinitializer] for aggregates). *)

val size_align : ctx -> Mir.ty -> int * int
(** Approximate (size, align) in bytes under the Phase 4 layout. *)

val int_bits : ctx -> Mir.ty -> int option
val is_signed_int : Mir.ty -> bool
val is_float : Mir.ty -> bool
val is_void : Mir.ty -> bool
val decl_of : ctx -> string list -> Mir.type_decl option
val base_name_of_path : string list -> string
val annotated_decl_of : ctx -> Mir.ty -> Hir.must_consume_decl option
val must_consume_ty : ctx -> Mir.ty -> bool
val is_sync_annotated : ctx -> Mir.ty -> bool
val struct_fields : ctx -> Mir.ty -> Hir.field list option
val enum_variants : ctx -> Mir.ty -> Hir.variant list option

val variant_index : ctx -> Mir.ty -> string list -> int
(** Opaque discriminant for a variant path (D-ERR-12); 0 when unknown. *)

val error_tag_base : ctx -> string -> int
(** Cumulative variant offset of an error enum, for universal [error] tags. *)

val field_index : ctx -> Mir.ty -> string -> int option

val field_offset : ctx -> Mir.ty -> string -> int option
(** Byte offset of a struct/record field under the Phase 4 layout. *)

val payload_fields : ctx -> Mir.ty -> string -> Hir.field list
val sanitize : string -> string

val fn_symbol : string -> string
(** LLVM symbol (without [@]) for a VA function name. *)

val fn_symbol_ctx : ctx -> string -> string
(** Like [fn_symbol], but a Linux libc target moves VA [main] to [va.main] so
    the C runtime startup owns [main]. *)

val datalayout : Va_base.Target.t -> string
val frozen_desc_name : Hir.ty -> string
val struct_size : ctx -> Hir.ty list -> int * int
val mangled : ctx -> Mir.ty -> string
