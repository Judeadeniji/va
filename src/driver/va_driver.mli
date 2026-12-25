(** Facade for the [va.driver] library. Only this library and [src/main.ml] may
    touch the filesystem or external tools. *)

module Discovery = Discovery
module Driver = Driver

val run : unit -> unit
