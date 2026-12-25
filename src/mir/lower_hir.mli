open Va_base

open Va_hir
(** Typed HIR -> SSA MIR lowering. Skeleton placeholder. *)

val lower_fn : Target.t -> Hir.item -> Mir.fn
val lower_item : Target.t -> Hir.item -> Mir.fn
val lower_module : Target.t -> Hir.module_ -> Mir.module_
