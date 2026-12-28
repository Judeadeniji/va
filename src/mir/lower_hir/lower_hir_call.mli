open Va_hir

val lower_call :
  addr_of_expr:
    (Lower_hir_builder.ops ->
    Lower_hir_builder.state ->
    Hir.expr ->
    Mir.value option) ->
  Lower_hir_builder.ops ->
  Lower_hir_builder.state ->
  Hir.expr ->
  Hir.call_kind ->
  Hir.expr ->
  Hir.arg list ->
  Mir.value
