open Va_base

(** Frame escape analysis over MIR provenance, plus the type-based sink rules
    for the frame-bound [backdrop.Backdrop] view: a value whose expanded type
    contains a view at any depth may live in a local, be passed down to a
    callee, be handed to a [thread.scope] child, and be a method receiver, but
    may not be returned, stored in an aggregate, global, or heap allocation,
    wrapped in an optional or error union, captured by a closure outside a
    scope, passed to an extern function, or sent to an unscoped spawn. Passing
    frame references downward to ordinary callees is allowed. *)

val check : Target.t -> Mir.module_ -> (unit, Diagnostic.t list) result
