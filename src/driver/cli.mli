(** Command-line parsing for the [va] driver.

    [va] with no arguments, [va help], [va -h], and [va --help] print help and
    exit 0. [va help <command>] and [va <command> --help] print per-command
    help. Unknown commands and flags get a did-you-mean suggestion; usage errors
    exit 2. *)

type command =
  | Build
  | Run
  | Dump_ir
  | Lex
  | Check
  | Explain
  | Test
  | Bench
  | Fmt
  | Doc
  | Lint
  | New
  | Init
  | Lsp
  | Fix
  | Add
  | Remove
  | Update
  | Publish
  | Completions
  | Env
  | Targets

type config = {
  command : command;
  target : Va_base.Target.t option;
  freestanding : bool;
  mode : Va_base.Target.mode;
  source : string option;
  dump_ir : bool;
  message_format : [ `Human | `Json ];
  error_limit : int;
  filter : string option;
  check_only : bool;
  output : string option;
  libs : string list;
  color : [ `Auto | `Always | `Never ];
  sanitize : string option;
  debug_info : bool;
  warn : string list;
  extra : string option;
  dry_run : bool;
  registry : string option;
  verbose : bool;
  quiet : bool;
  emit_bin : bool;
  emit_asm : bool;
  emit_llvm_ir : bool;
  emit_docs : bool;
  run_args : string list;
}

type outcome = Config of config | Help | Version | Invalid_cli

val version : string
val show : config -> string
val command_name : command -> string

val eval : unit -> outcome
(** Parse [Sys.argv], printing help/version/errors as needed. *)
