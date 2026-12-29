open Va_base

val emit : ?sanitize:string list -> Target.t -> string
(** Thread-sanitizer runtime IR (vector-clock race detector), or no-op stubs
    when [--sanitize thread] is off or the target has no threads. *)
