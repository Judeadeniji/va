(** Emitted VA panic runtime (D-ERR-13, D-RUN-4): panic state globals,
    [__va_panic_set], [__va_panic_exit] (print + exit 101), [panic]/[assert]
    builtin bodies, raw OS write/exit with no libc (D-CMP-3). *)

val emit : ?sanitize:string list -> Va_base.Target.t -> string
val kind_message : Va_mir.Mir.trap_kind -> string
val kind_code : Va_mir.Mir.trap_kind -> int
