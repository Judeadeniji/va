(** Vector intrinsic checking: safe slice load/store, shuffle/select, and
    reductions. [check] returns the result type, the payload for the HIR
    intrinsic field slot (the shuffle mask), and the value arguments that
    survive into HIR. *)

val expected_args :
  string -> Hir.ty option -> Hir.ty option -> Hir.ty option list option
(** Expected types for the value arguments, when they differ from the generic
    first-argument rule. [None] means use the generic rule. *)

val check :
  Typeck_state.ctx ->
  Va_base.Span.t ->
  string ->
  Hir.ty option ->
  Va_syntax.Ast.expr list ->
  Hir.expr list ->
  (Hir.ty * string option * Hir.expr list) option
(** [check ctx span name ty_arg original_args checked_args]. [None] when [name]
    is not a vector intrinsic handled here. *)
