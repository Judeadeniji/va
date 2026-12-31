(** Unreachable-code diagnostics (D-CTL-7): one per dead region, warning [W0503]
    in debug, error [E0503] in release modes. *)

val unreachable_diags : Va_base.Target.t -> Mir.fn -> Va_base.Diagnostic.t list
