val validate_attributes :
  Typeck_state.ctx -> position:string -> Va_syntax.Ast.attribute list -> unit

val layout_of_attrs : Va_syntax.Ast.attribute list -> Hir.layout
val link_libs_of_attrs : Va_syntax.Ast.attribute list -> string list

val vec_in_type : Typeck_state.ctx -> string list -> Hir.ty -> Hir.ty option
(** The first vector type reachable inside a type without crossing a pointer.
    Vectors cannot cross the C boundary. *)

val vec_c_boundary_message : Hir.ty -> string
(** Plain diagnostic for a vector at the C boundary, naming the fix. *)

val validate_extern :
  Typeck_state.ctx ->
  Va_base.Span.t ->
  Va_syntax.Ast.item ->
  string option ->
  Hir.ty list ->
  Hir.ty ->
  unit

val attr_name_arg : Va_syntax.Ast.attribute -> string option
val attr_name_args : Va_syntax.Ast.attribute -> (string * Va_base.Span.t) list
val inline_of_attrs : Va_syntax.Ast.attribute list -> string option
val cold_of_attrs : Va_syntax.Ast.attribute list -> bool
val deprecated_of_attrs : Va_syntax.Ast.attribute list -> string option

val guard_of_attrs :
  Typeck_state.ctx ->
  Va_syntax.Ast.fn_sig ->
  Va_syntax.Ast.attribute list ->
  (int * Hir.ty) option
