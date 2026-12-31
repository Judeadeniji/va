val doc : Cli.config -> unit
val lint : Cli.config -> unit
val new_package : Cli.config -> unit
val init_package : Cli.config -> unit
val fix_methods : Cli.config -> unit

val apply_fixes : string -> Va_base.Diagnostic.t list -> string * int
(** Apply non-overlapping machine fixes; returns new source and count. *)
