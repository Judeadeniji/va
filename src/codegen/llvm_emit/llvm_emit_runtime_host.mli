(** Hosted runtime helpers for stdlib fs/os/process/thread/time. *)

val emit : Va_base.Target.t -> string

val emit_stubs : Va_base.Target.t -> string
(** Trap stubs for hosted helpers, for freestanding builds. *)
