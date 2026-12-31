(** Shared expression-checking helpers and the recursive callback type used by
    the split [typeck_expr] components. *)

type check_expr_fn =
  Typeck_state.ctx ->
  Name_res.env ->
  expected:Hir.ty option ->
  Va_syntax.Ast.expr ->
  Hir.expr

val mk : Hir.ty -> Hir.expr_desc -> Va_base.Span.t -> Hir.expr
val invalid : Va_base.Span.t -> Hir.expr
val literal_kind : Va_syntax.Ast.literal_kind -> Hir.literal_kind

val check_assignable :
  Typeck_state.ctx -> Va_base.Span.t -> Hir.ty -> Hir.ty -> string -> unit

val through_optional : Va_syntax.Ast.expr -> bool
val error_pointer_into_optional : Typeck_state.ctx -> Va_base.Span.t -> unit

val union_payload_place :
  Typeck_state.ctx ->
  Name_res.env ->
  root_counts:bool ->
  Va_syntax.Ast.expr ->
  string option

val error_pointer_into_union :
  Typeck_state.ctx -> Va_base.Span.t -> string -> unit

val path_names : Va_syntax.Ast.ident list -> string list
val builtin_variants : string list -> string list option
val builtin_type_names : string list
val suggestion : Name_res.env -> string -> string
val root_decl : Name_res.env -> Va_syntax.Ast.expr -> Name_res.decl_kind option
