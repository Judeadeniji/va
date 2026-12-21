open Va_base
(** Name resolution. Skeleton placeholder. *)

val resolve_expr : Target.t -> Hir.expr -> (Hir.expr, Diagnostic.t list) result
val resolve_item : Target.t -> Hir.item -> (Hir.item, Diagnostic.t list) result
