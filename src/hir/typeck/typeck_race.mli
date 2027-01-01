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

val check_parallel :
  Typeck_state.ctx ->
  Name_res.env ->
  Va_base.Span.t ->
  Hir.fn_ty ->
  Hir.expr list ->
  unit
(** Check a [thread.parallel_chunks] call: element types classify as crossable
    and the worker is a named function or a closure literal with classified
    captures. *)

val check_sync :
  Typeck_state.ctx ->
  Name_res.env ->
  Va_base.Span.t ->
  string ->
  Hir.fn_ty ->
  Hir.expr list ->
  unit
(** Payload/element classification and callback form for sync calls (decision
    0088). *)

val sync_callback_bases : string list
(** Sync defining-function bases whose callback argument runs under a lock. *)

val sync_base_of_callee :
  Typeck_state.ctx -> Va_syntax.Ast.expr -> string option
(** The sync defining-function base a callee expression names, if any. *)

val contains_must_consume : Typeck_state.ctx -> Hir.ty -> bool
(** Whether a type is or contains a must-consume handle, annotated user types
    included. *)
