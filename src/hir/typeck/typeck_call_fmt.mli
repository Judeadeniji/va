val mk : Hir.ty -> Hir.expr_desc -> Va_base.Span.t -> Hir.expr
val path_names : Va_syntax.Ast.ident list -> string list

val is_fmt_callee :
  Typeck_state.ctx -> Name_res.env -> Va_syntax.Ast.expr -> string option

val check_fmt :
  Typeck_state.checker ->
  Typeck_state.ctx ->
  Name_res.env ->
  string ->
  Va_syntax.Ast.arg list ->
  Va_base.Span.t ->
  check_expr:
    (Typeck_state.ctx ->
    Name_res.env ->
    expected:Hir.ty option ->
    Va_syntax.Ast.expr ->
    Hir.expr) ->
  Hir.expr

val conversion_target :
  Typeck_state.ctx -> Name_res.env -> Va_syntax.Ast.expr -> Hir.ty option

val conversion_ok :
  Typeck_state.ctx -> Va_base.Span.t -> Hir.ty -> Hir.ty -> unit
