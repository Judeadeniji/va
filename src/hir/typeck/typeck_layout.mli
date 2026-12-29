val size_align_of_ty : Typeck_state.ctx -> Hir.ty -> (int * int) option
(** Size and alignment in bytes, mirroring codegen layout. [None] when the
    layout is not known at compile time. *)

val field_offset : Typeck_state.ctx -> Hir.ty -> string -> int option

val layout_of_ast_ty :
  Typeck_state.ctx -> Va_syntax.Ast.ty -> (int * int) option

val offset_of_ast_ty :
  Typeck_state.ctx -> Va_syntax.Ast.ty -> string -> int option
