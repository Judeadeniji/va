open Va_base

(** D-MEM-14 frame/backdrop escape analysis over MIR provenance: return,
    outer-frame/global/heap store, and unscoped [thread.spawn] capture of frame
    references or stack-linked Backdrop nodes are rejected (D-CON-8, D-CON-15).
    Passing frame references downward to ordinary callees is allowed. *)

val check : Target.t -> Mir.module_ -> (unit, Diagnostic.t list) result
