val size_align_of_ty : Typeck_state.ctx -> Hir.ty -> (int * int) option
(** Size and alignment in bytes, mirroring codegen layout. [None] when the
    layout is not known at compile time. *)

val field_offset : Typeck_state.ctx -> Hir.ty -> string -> int option

val layout_of_ast_ty :
  Typeck_state.ctx -> Va_syntax.Ast.ty -> (int * int) option

val offset_of_ast_ty :
  Typeck_state.ctx -> Va_syntax.Ast.ty -> string -> int option

val vec_shape_of_ast_ty :
  Typeck_state.ctx -> Va_syntax.Ast.ty -> (string option * int) option
(** Lane type name and lane count when the written type is a vector, through
    aliases. For comptime [@splat] evaluation. *)
