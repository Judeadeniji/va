(** Half-open UTF-8 byte spans. Pure data. *)

type file_id = int

type t = {
  file_id : file_id;
  start_off : int;
  end_off : int;
}

val dummy : t
val make : ?file_id:file_id -> int -> int -> t
val show : t -> string
