(** CLI argument definitions using cmdliner. Evaluation reports an outcome;
    process output and exit status live in [Driver]. *)

type command = Build | Run | Dump_ir

type config = {
  command : command;
  target : Va_base.Target.t option;
  freestanding : bool;
  mode : Va_base.Target.mode;
}

type outcome =
  | Config of config
  | Help
  | Version
  | Invalid_cli

val show : config -> string

(** Parse [Sys.argv] and report what the driver should do. *)
val eval : unit -> outcome
