open Va_base

(** CLI argument definitions using cmdliner. Evaluation reports an outcome;
    process output and exit status live in [Driver]. *)

type command = Build | Run | Dump_ir | Lex | Check | Explain | Test | Bench

type config = {
  command : command;
  target : Target.t option;
  freestanding : bool;
  mode : Target.mode;
  source : string option;
  dump_ir : bool;
  message_format : [ `Human | `Json ];
  error_limit : int;
  filter : string option;
}

type outcome = Config of config | Help | Version | Invalid_cli

val show : config -> string

val eval : unit -> outcome
(** Parse [Sys.argv] and report what the driver should do. *)
