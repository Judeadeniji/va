(** Type resolution (AST type -> HIR type), assignability, unification, literal
    fitting, and the known stdlib surface (builtin, mem.Allocator,
    io.Reader/Writer, fmt, thread.JoinHandle) resolved without user generics
    (D-TYP-21, D-STD-10). *)

val primitive_of_name : string -> Hir.ty option
val resolve_ty : Typeck_state.ctx -> Va_syntax.Ast.ty -> Hir.ty
val resolve_named_path : Typeck_state.ctx -> string list -> string list option

val resolve_named_path_checked :
  Typeck_state.ctx -> Va_base.Span.t -> string list -> string list option

val canonical_of : Typeck_state.ctx -> string -> string
val is_instantiation_of : Typeck_state.ctx -> string -> bool
val is_same_package : Typeck_state.ctx -> string -> bool
val imported_instantiation_hash : string -> string option
val in_instantiation : Typeck_state.ctx -> string -> bool
val is_imported_instantiation : Typeck_state.ctx -> string -> bool
val resolve_field : Typeck_state.ctx -> Va_syntax.Ast.field -> Hir.field
val resolve_param : Typeck_state.ctx -> Va_syntax.Ast.param -> Hir.param
val fn_ty_of_sig : Typeck_state.ctx -> Va_syntax.Ast.fn_sig -> Hir.fn_ty
val ty_equal : Hir.ty -> Hir.ty -> bool
val has_invalid : Hir.ty -> bool
val assignable : Typeck_state.ctx -> Hir.ty -> Hir.ty -> bool
val unify : Typeck_state.ctx -> Hir.ty -> Hir.ty -> Hir.ty option
val is_int : Hir.ty -> bool
val is_float : Hir.ty -> bool
val is_numeric : Hir.ty -> bool
val is_error_ty : Typeck_state.ctx -> Hir.ty -> bool
val error_set_of : Hir.ty -> string list list option
val int_literal_value : string -> int64 option
val int_literal_fits : string -> Hir.int_width -> bool
val int_literal_default_width : string -> Hir.int_width option
val literal_base_ty : string -> Hir.ty option
val struct_fields : Typeck_state.ctx -> string list -> Hir.field list option
val display_ty : Typeck_state.ctx -> Hir.ty -> string

val check_field_vis :
  Typeck_state.ctx -> string list -> Hir.field -> Va_base.Span.t -> unit

val enum_variants :
  Typeck_state.ctx -> string list -> (bool * Hir.variant list) option

val is_stdlib_module : string -> bool
val in_stdlib_package : Typeck_state.ctx -> string -> bool
val package_hash_matches : Typeck_state.ctx -> string -> string -> bool
val is_imported_alias : Typeck_state.ctx -> string -> bool
val is_unimported_stdlib : Typeck_state.ctx -> string -> bool

val error_unimported_stdlib :
  Typeck_state.ctx -> Va_base.Span.t -> string -> unit

val module_member_ty : string -> string -> Hir.ty option
val builtin_member_ty : string -> Hir.ty option
val method_ty : Typeck_state.ctx -> Hir.ty -> string -> Hir.ty option
val zero_initializable : Hir.ty -> bool

val normalize_module_id : string -> string
(** Normalized import path used as the qualifier in imported nominal type
    identity: ["./a"], ["a"], and ["a.va"] all become ["a"]. *)

val module_id_of_alias : Typeck_state.ctx -> string -> string
val imported_key : string -> string -> string
