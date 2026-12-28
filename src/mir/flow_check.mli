open Va_base

(** D-CTL-9 flow analysis over MIR CFG: definite initialization, unreachable
    code (D-CTL-7), and must-consume linearity for [thread.JoinHandle(T)] /
    [backdrop.CancelSource] on every exit path. Diagnostic codes E0500-E0503
    (MIR block, flagged). *)

val check :
  Target.t -> Mir.module_ -> (Diagnostic.t list, Diagnostic.t list) result
(** Ok carries warning diagnostics (e.g. W0503 unreachable in debug). *)
