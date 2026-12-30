(** Runtime helper for the vector slice bounds panic, whose message names the
    offset, lane count, and slice length. *)

val emit : Va_base.Target.t -> string
