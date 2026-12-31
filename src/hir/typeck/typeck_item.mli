(** Item and module lowering: two-pass declaration collection (D-VAL-3 module
    order independence), function/struct/enum/alias/ binding/test checking,
    duplicate detection. *)

val collect_decls : Typeck_state.ctx -> Va_syntax.Ast.file -> Typeck_state.decls

val module_env :
  Typeck_state.checker -> Typeck_state.ctx -> Va_syntax.Ast.file -> Name_res.env

val check_item :
  Typeck_state.checker ->
  Typeck_state.ctx ->
  Name_res.env ->
  Va_syntax.Ast.item ->
  Hir.item
