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
