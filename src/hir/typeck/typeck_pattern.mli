val define_local :
  Typeck_state.ctx ->
  Name_res.env ->
  string ->
  Hir.ty ->
  bool ->
  Va_base.Span.t ->
  Name_res.env

val check_pattern :
  Typeck_state.checker ->
  Typeck_state.ctx ->
  Name_res.env ->
  Hir.ty ->
  bool ->
  Va_syntax.Ast.pattern ->
  Name_res.env * Hir.pattern
