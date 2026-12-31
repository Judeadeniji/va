(** Structured compiler diagnostics. Pure data. *)

type severity = Error | Warning | Note | Help

type fix = {
  fix_title : string;
  fix_span : Span.t;
  fix_text : string option;
  fix_from_span : Span.t option;
}
(** A mechanical, behavior-preserving fix: replace [fix_span] with [fix_text],
    or with the source text of [fix_from_span] when the replacement is a slice
    of the original source. Exactly one of [fix_text] and [fix_from_span] is
    set. [va lint --fix] and the editor quick fix apply the same payload. *)

type t = {
  severity : severity;
  code : string;
  message : string;
  span : Span.t;
  label : string option;
  secondary : (Span.t * string) list;
  children : t list;
  fix : fix option;
}

val error :
  ?code:string ->
  ?span:Span.t ->
  ?label:string ->
  ?secondary:(Span.t * string) list ->
  ?children:t list ->
  ?fix:fix ->
  string ->
  t

val warning :
  ?code:string ->
  ?span:Span.t ->
  ?label:string ->
  ?secondary:(Span.t * string) list ->
  ?children:t list ->
  ?fix:fix ->
  string ->
  t

val note : ?code:string -> ?span:Span.t -> string -> t
val help : ?code:string -> ?span:Span.t -> string -> t
val with_label : t -> string -> t
val with_secondary : t -> Span.t -> string -> t
val with_child : t -> t -> t
val with_fix : t -> fix -> t
val show : t -> string
val severity_string : severity -> string

val render_human : ?color:bool -> file:string -> source:string -> t -> string
(** Human format with source snippet and caret span. With [~color:true],
    severity, gutter, carets, and labels are styled per segment; the source text
    itself stays plain. *)

val render_json : file:string -> source:string -> t -> string
(** D-DIA-4 NDJSON record, schema 1. *)

val explain : string -> string option
(** D-DIA-2 registry lookup for [va explain]. *)

val known_codes : string list
