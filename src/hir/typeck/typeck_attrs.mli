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

val attr_name_arg : Va_syntax.Ast.attribute -> string option
val inline_of_attrs : Va_syntax.Ast.attribute list -> string option
val cold_of_attrs : Va_syntax.Ast.attribute list -> bool
val deprecated_of_attrs : Va_syntax.Ast.attribute list -> string option
