(** Operator, literal-collection, record, and intrinsic expression checking. *)

val check_unary :
  Typeck_state.ctx ->
  Name_res.env ->
  expected:Hir.ty option ->
  Va_syntax.Ast.unop ->
  Va_syntax.Ast.expr ->
  Va_base.Span.t ->
  check_expr:Typeck_expr_common.check_expr_fn ->
  Hir.expr

val check_binary :
  Typeck_state.ctx ->
  Name_res.env ->
  expected:Hir.ty option ->
  Va_syntax.Ast.binop ->
  Va_syntax.Ast.expr ->
  Va_syntax.Ast.expr ->
  Va_base.Span.t ->
  check_expr:Typeck_expr_common.check_expr_fn ->
  Hir.expr

val check_list :
  Typeck_state.ctx ->
  Name_res.env ->
  expected:Hir.ty option ->
  Va_syntax.Ast.expr list ->
  Va_base.Span.t ->
  check_expr:Typeck_expr_common.check_expr_fn ->
  Hir.expr

val check_record :
  Typeck_state.ctx ->
  Name_res.env ->
  expected:Hir.ty option ->
  Va_syntax.Ast.ident list option ->
  (Va_syntax.Ast.ident * Va_syntax.Ast.expr) list ->
  Va_base.Span.t ->
  check_expr:Typeck_expr_common.check_expr_fn ->
  Hir.expr

val check_intrinsic :
  Typeck_state.ctx ->
  Name_res.env ->
  expected:Hir.ty option ->
  Va_syntax.Ast.ident ->
  Va_syntax.Ast.expr list ->
  Va_base.Span.t ->
  check_expr:Typeck_expr_common.check_expr_fn ->
  Hir.expr

val denoted_type :
  Typeck_state.ctx -> Va_syntax.Ast.expr -> Hir.expr -> Hir.ty option
(** The type a checked operand denotes, when it denotes one: a type expression,
    a type name, or a module member that is a type. *)
