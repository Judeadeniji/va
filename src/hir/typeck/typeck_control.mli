(** Control-expression checking: if/capture/narrowing, switch exhaustiveness and
    payload bindings, while, and closures. *)

val check_if :
  Typeck_state.checker ->
  Typeck_state.ctx ->
  Name_res.env ->
  expected:Hir.ty option ->
  Va_syntax.Ast.if_expr ->
  Va_base.Span.t ->
  check_expr:Typeck_expr_common.check_expr_fn ->
  Hir.expr

val check_switch :
  Typeck_state.checker ->
  Typeck_state.ctx ->
  Name_res.env ->
  expected:Hir.ty option ->
  Va_syntax.Ast.expr ->
  Va_syntax.Ast.arm list ->
  Va_base.Span.t ->
  check_expr:Typeck_expr_common.check_expr_fn ->
  Hir.expr

val check_while :
  Typeck_state.checker ->
  Typeck_state.ctx ->
  Name_res.env ->
  Va_syntax.Ast.ident option ->
  Va_syntax.Ast.expr ->
  Va_syntax.Ast.ident option ->
  Va_syntax.Ast.block ->
  Va_base.Span.t ->
  check_expr:Typeck_expr_common.check_expr_fn ->
  Hir.expr

val check_closure :
  Typeck_state.checker ->
  Typeck_state.ctx ->
  Name_res.env ->
  expected:Hir.ty option ->
  Va_syntax.Ast.fn_sig ->
  Va_syntax.Ast.block ->
  Va_base.Span.t ->
  check_expr:Typeck_expr_common.check_expr_fn ->
  Hir.expr
