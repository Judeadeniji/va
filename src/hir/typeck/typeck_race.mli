(** Data-race classification (decision 0086): which values may cross a thread
    boundary in safe code. Structural over the type, with a short exemption list
    for internally synchronized stdlib types. No borrow checker, no user
    markers. *)

val check_spawn :
  Typeck_state.ctx -> Name_res.env -> Va_base.Span.t -> Hir.expr list -> unit
(** Check a [thread.spawn] call's checked arguments: the function value (named
    function or closure literal with classified captures; any other function
    value has unknown captures and is rejected), extra argument values, and the
    join result type. No-op inside [unsafe], where the programmer asserts the
    synchronization. *)
