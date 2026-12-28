open Va_hir

(** Control-flow expression lowering: [if]/[switch]/[while] as values with
    block-parameter joins, switch pattern dispatch, labeled loop exits. Split
    from expression lowering for the 600-line cap. *)

val lower_control :
  Lower_hir_builder.ops -> Lower_hir_builder.state -> Hir.expr -> Mir.value
