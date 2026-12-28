open Va_hir

(** Expression lowering: typed HIR expressions to SSA MIR values. Evaluation
    order is source order (D-SYN-9); [&&]/[||] short-circuit; checked
    arithmetic, bounds, and null unwrap lower to trap-capable instructions
    (D-SAF-1/2/5); postfix [?] threads errdefer/defer cleanup onto the error
    edge (D-CTL-6). *)

val lower_expr :
  Lower_hir_builder.ops -> Lower_hir_builder.state -> Hir.expr -> Mir.value

val coerce :
  Lower_hir_builder.state -> Mir.value -> Hir.ty -> Va_base.Span.t -> Mir.value
(** Optional/error-union/slice widening at joins, stores, and returns. *)

val addr_of_expr :
  Lower_hir_builder.ops ->
  Lower_hir_builder.state ->
  Hir.expr ->
  Mir.value option
(** Address of a place expression (name, field, index), if it is one. *)
