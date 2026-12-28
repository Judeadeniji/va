val visibility : Va_syntax.Ast.visibility -> Hir.visibility
val collect_decls : Typeck_state.ctx -> Va_syntax.Ast.file -> Typeck_state.decls
val fn_symbol : Typeck_state.ctx -> Va_syntax.Ast.item -> Name_res.symbol option

val module_env :
  Typeck_state.checker -> Typeck_state.ctx -> Va_syntax.Ast.file -> Name_res.env
