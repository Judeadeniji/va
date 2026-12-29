(** Checking declarations from top-level branches that are dead for non-target
    reasons (constant flags, [builtin.optimize]). They typecheck as if enabled,
    shadowing taken names, but nothing is exported or compiled. Errors count;
    warnings are suppressed. *)

val check :
  Typeck_state.checker ->
  Typeck_state.ctx ->
  Name_res.env ->
  Va_syntax.Ast.file ->
  Va_syntax.Ast.item list ->
  unit
