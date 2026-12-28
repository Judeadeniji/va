open Va_base
open Va_hir

(** Typed HIR -> SSA MIR lowering (D-CMP-2). Facade over builder, expression,
    control, and statement lowering. *)

val lower_fn : Target.t -> Hir.item -> Mir.fn
val lower_item : Target.t -> Hir.item -> Mir.fn
val lower_module : Target.t -> Hir.module_ -> Mir.module_
