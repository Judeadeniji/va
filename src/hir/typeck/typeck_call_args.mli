(** Argument checking against a function type: named/positional binding, arity,
    spread, and atomic ordering validation. Ordering is part of an atomic
    operation's meaning, so it is written as an enum variant at the call site
    and validated here against the parameter name the sync package declares. *)

val check_against :
  Typeck_state.ctx ->
  Name_res.env ->
  Va_base.Span.t ->
  Hir.fn_ty ->
  Va_syntax.Ast.arg list ->
  check_expr:Typeck_expr_common.check_expr_fn ->
  skip_first:bool ->
  Hir.arg list

val check_spawn_args :
  Typeck_state.ctx ->
  Name_res.env ->
  Va_base.Span.t ->
  Va_syntax.Ast.arg list ->
  check_expr:Typeck_expr_common.check_expr_fn ->
  Hir.arg list
