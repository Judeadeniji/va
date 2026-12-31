(** Flow narrowing recognizer: places a condition proves on each side. *)

val facts_of :
  Typeck_state.ctx ->
  Name_res.env ->
  Va_syntax.Ast.expr ->
  Typeck_state.narrowing_fact list

val apply :
  Typeck_state.ctx ->
  Typeck_state.narrowing_fact list ->
  then_side:bool ->
  Typeck_state.ctx

val place_of :
  Typeck_state.ctx ->
  Name_res.env ->
  Va_syntax.Ast.expr ->
  (string * Hir.ty * Va_base.Span.t) option
(** The place a check talks about (a name, or one field of a name), with its
    declared type and binding span. *)
