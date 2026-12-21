open Va_base
(** Level-2 [builtin] constant folding and dead-branch pruning (D-STD-10).

    Runs before name resolution and typechecking. Skeleton placeholder. *)

val prune_expr : Target.t -> Hir.expr -> Hir.expr
val prune_item : Target.t -> Hir.item -> Hir.item
