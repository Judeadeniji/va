(** Block/statement/pattern checking: bindings and bind-vs-assign (D-VAL-1),
    shadowing (D-VAL-4), assignment mutability, return/break/ continue,
    defer/errdefer (D-CTL-6), for loops (D-CTL-3). *)

val check_block :
  Typeck_state.checker ->
  Typeck_state.ctx ->
  Name_res.env ->
  expected:Hir.ty option ->
  Va_syntax.Ast.block ->
  Hir.block

val check_stmt :
  Typeck_state.checker ->
  Typeck_state.ctx ->
  Name_res.env ->
  Va_syntax.Ast.stmt ->
  Name_res.env * Hir.stmt list

val check_pattern :
  Typeck_state.checker ->
  Typeck_state.ctx ->
  Name_res.env ->
  Hir.ty ->
  bool ->
  Va_syntax.Ast.pattern ->
  Name_res.env * Hir.pattern
(** The bool is mutability of introduced bindings. *)

val check_binding :
  Typeck_state.checker ->
  Typeck_state.ctx ->
  Name_res.env ->
  Va_syntax.Ast.binding ->
  Va_base.Span.t ->
  Name_res.env * Hir.item
