(** Command metadata and help text for the [va] CLI. *)

type command_info = {
  group : string;
  name : string;
  summary : string;
  usage : string;
  examples : string list;
  flags : string list;
  min_args : int;
  max_args : int;
  arg_name : string;
}

val commands : command_info list
val find : string -> command_info option
val flag_doc : string -> string option
val all_flags : string list
val render_main : color:bool -> string
val render_command : color:bool -> command_info -> string

val suggest : string -> string list -> string option
(** Closest candidate by edit distance, for did-you-mean messages. *)
