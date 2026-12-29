(** Validation for the unevaluated declaration operand of [@name_of].

    The operand is a declaration reference, not a value expression: it is
    resolved (so unknown names, private members, and missing fields are
    diagnostics) but never evaluated, so it needs no [unsafe] block for a
    mutable global, triggers no must-consume or narrowing effects, and a call
    operand is rejected instead of being checked as a call. Generic type
    instantiations and template names are resolved earlier, during generic
    expansion, and reach this module already folded to a string literal. *)

val decl_name :
  Typeck_state.ctx ->
  Name_res.env ->
  Va_syntax.Ast.expr list ->
  Va_base.Span.t ->
  check_expr:Typeck_expr_common.check_expr_fn ->
  string option
(** [decl_name ctx env args span ~check_expr] returns the last identifier of the
    single declaration operand as written, or [None] after recording a plain
    diagnostic. *)
