(** The [builtin] fact surface in name position. *)

val check_path :
  Typeck_state.ctx -> string list -> Va_base.Span.t -> Hir.expr option
(** [check_path ctx rest span] handles a [builtin.<rest>] path that is an enum
    type or variant, [os.is_unix], a string-fact length, or a renamed spelling
    with its diagnostic. [None] means an ordinary fact member, handled by the
    module-member table. *)
