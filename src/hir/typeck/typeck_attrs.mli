val validate_attributes :
  Typeck_state.ctx -> position:string -> Va_syntax.Ast.attribute list -> unit

val layout_of_attrs : Va_syntax.Ast.attribute list -> Hir.layout
val link_libs_of_attrs : Va_syntax.Ast.attribute list -> string list

val validate_extern :
  Typeck_state.ctx ->
  Va_base.Span.t ->
  Va_syntax.Ast.item ->
  string option ->
  Hir.ty list ->
  Hir.ty ->
  unit
