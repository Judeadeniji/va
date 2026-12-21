(** Structured compiler diagnostics. Pure data. *)

type severity = Error | Warning | Note | Help

type t = {
  severity : severity;
  code : string;
  message : string;
  span : Span.t;
}

val error : ?code:string -> ?span:Span.t -> string -> t
val show : t -> string
