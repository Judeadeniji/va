(** Structured compiler diagnostics. Pure data. *)

type severity = Error | Warning | Note | Help
type t = { severity : severity; code : string; message : string; span : Span.t }

val error : ?code:string -> ?span:Span.t -> string -> t
val show : t -> string

val render_human : file:string -> source:string -> t -> string
(** D-DIA-1 human format with source snippet and caret span. *)

val render_json : file:string -> source:string -> t -> string
(** D-DIA-4 NDJSON record, schema 1. *)

val explain : string -> string option
(** D-DIA-2 registry lookup for [va explain]. *)

val known_codes : string list
