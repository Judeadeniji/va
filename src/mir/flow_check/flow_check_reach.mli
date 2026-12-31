(** Unreachable-code diagnostics: one per dead region, always the error [E0503],
    in every build mode. It travels in the warning channel so [-Wno-unreachable]
    can suppress it; the driver fails the build on any that remain. *)

val unreachable_diags : Va_base.Target.t -> Mir.fn -> Va_base.Diagnostic.t list
