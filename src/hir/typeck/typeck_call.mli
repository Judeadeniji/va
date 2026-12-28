(** Call checking: normal calls, named/rest/spread arguments (D-FUN-5), receiver
    method sugar (D-FUN-6), [T(x)] conversions (D-TYP-12), enum variant
    constructors, [extern] calls (unsafe, D-SAF-12), [fmt.*] validation
    (D-STD-10), [thread.spawn]/[scope] (D-CON-2). *)

val check :
  Typeck_state.checker ->
  Typeck_state.ctx ->
  Name_res.env ->
  expected:Hir.ty option ->
  Va_syntax.Ast.expr ->
  Va_syntax.Ast.arg list ->
  Va_base.Span.t ->
  check_expr:
    (Typeck_state.ctx ->
    Name_res.env ->
    expected:Hir.ty option ->
    Va_syntax.Ast.expr ->
    Hir.expr) ->
  Hir.expr
