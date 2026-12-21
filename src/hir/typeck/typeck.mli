open Va_base
(** Typechecker, compile-time [fmt] validation, and [unsafe] gating (D-SAF-12).

    Skeleton placeholder. *)

val check_expr : Target.t -> Hir.expr -> (Hir.expr, Diagnostic.t list) result
val check_item : Target.t -> Hir.item -> (Hir.item, Diagnostic.t list) result
val check_format_string : Target.t -> string -> (unit, Diagnostic.t list) result
