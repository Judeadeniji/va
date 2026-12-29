(** Shell completion scripts for the [va] CLI. *)

val script : string -> string option
(** [script shell] for ["bash"], ["zsh"], or ["fish"]. *)
