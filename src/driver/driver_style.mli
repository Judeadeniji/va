(** Terminal color resolution and painting for CLI output.

    Precedence: explicit [--color=always|never] wins; then a non-empty
    [NO_COLOR] disables; then [CLICOLOR_FORCE] (non-empty, not ["0"]) enables;
    then [CLICOLOR=0] or [TERM=dumb]/unset disables; otherwise color follows
    whether the destination stream is a terminal. *)

val enabled : [ `Auto | `Always | `Never ] -> Unix.file_descr -> bool
(** [enabled choice fd] resolves color for output to [fd]. *)

val resolve :
  [ `Auto | `Always | `Never ] ->
  isatty:bool ->
  env:(string -> string option) ->
  bool
(** Pure resolver, exposed for tests. *)

val paint : bool -> string -> string -> string
(** [paint on code text] wraps [text] in ANSI [code] when [on]. *)

val bold : bool -> string -> string
val dim : bool -> string -> string
val error : bool -> string -> string
val warning : bool -> string -> string
val success : bool -> string -> string
val accent : bool -> string -> string

val fail_with : [ `Auto | `Always | `Never ] -> string -> 'a
(** Print [msg] to stderr as an error and exit 1. Messages that are already
    formatted diagnostics or JSON print unchanged; plain messages get a styled
    [error:] prefix. *)
