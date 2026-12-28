(** Name and field resolution for expressions: locals, module members, enum
    variants, builtin/stdlib paths, and field access. *)

val check_name :
  Typeck_state.ctx ->
  Name_res.env ->
  Va_syntax.Ast.ident list ->
  Va_base.Span.t ->
  Hir.expr

val field_of :
  Typeck_state.ctx ->
  Hir.expr ->
  Va_syntax.Ast.ident ->
  Va_base.Span.t ->
  Hir.expr

val check_field :
  Typeck_state.ctx ->
  Name_res.env ->
  Va_syntax.Ast.expr ->
  Va_syntax.Ast.ident ->
  Va_base.Span.t ->
  check_expr:Typeck_expr_common.check_expr_fn ->
  Hir.expr
