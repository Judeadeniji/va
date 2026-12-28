open Va_base
open Va_hir

val lower_fn_item :
  bind_pattern:
    (Lower_hir_builder.ops ->
    Lower_hir_builder.state ->
    Hir.pattern ->
    Mir.value ->
    unit) ->
  lower_block:
    (Lower_hir_builder.ops -> Lower_hir_builder.state -> Hir.block -> Mir.value) ->
  target:Target.t ->
  fn_names:string list ->
  global_names:string list ->
  ?decls:Mir.type_decl list ->
  Hir.item ->
  Mir.fn * Mir.fn list

val lower_module :
  bind_pattern:
    (Lower_hir_builder.ops ->
    Lower_hir_builder.state ->
    Hir.pattern ->
    Mir.value ->
    unit) ->
  lower_block:
    (Lower_hir_builder.ops -> Lower_hir_builder.state -> Hir.block -> Mir.value) ->
  Target.t ->
  Hir.module_ ->
  Mir.module_

val lower_function :
  bind_pattern:
    (Lower_hir_builder.ops ->
    Lower_hir_builder.state ->
    Hir.pattern ->
    Mir.value ->
    unit) ->
  lower_block:
    (Lower_hir_builder.ops -> Lower_hir_builder.state -> Hir.block -> Mir.value) ->
  target:Target.t ->
  ?decls:Mir.type_decl list ->
  fn_names:string list ->
  global_names:string list ->
  name:string ->
  params:Hir.param list ->
  ret:Hir.ty ->
  body:Hir.block option ->
  span:Va_base.Span.t ->
  test:bool ->
  extern_:string option ->
  ?variadic:bool ->
  ?inline:string option ->
  ?cold:bool ->
  ?scope:bool ->
  unit ->
  Mir.fn list
