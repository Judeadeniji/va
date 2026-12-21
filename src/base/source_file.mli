(** Source file identity. Pure data; holds no file contents. *)

type t = {
  id : Span.file_id;
  path : string;
}

val make : ?id:Span.file_id -> string -> t
val show : t -> string
