open Va_base
(** D-CTL-9 flow analysis: definite initialization, reachability (D-CTL-7), and
    must-consume linearity for [JoinHandle(T)] / [CancelSource].

    Skeleton placeholder. *)

val check : Target.t -> Mir.module_ -> (unit, Diagnostic.t list) result
