open Va_base
open Va_hir

(** Statement, block, item, and module lowering. Block exit threads defer
    cleanup (LIFO) onto fallthrough; return/break/continue thread cleanup for
    every defer registered inside the exited scopes, with errdefers on error
    returns (D-CTL-6, D-MEM-11). *)

val lower_block :
  Lower_hir_builder.ops -> Lower_hir_builder.state -> Hir.block -> Mir.value

val lower_fn_item :
  target:Target.t ->
  fn_names:string list ->
  global_names:string list ->
  ?decls:Mir.type_decl list ->
  Hir.item ->
  Mir.fn * Mir.fn list
(** Lowered function plus any lifted closures. *)

val lower_module : Target.t -> Hir.module_ -> Mir.module_
