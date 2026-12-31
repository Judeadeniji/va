(** Command-line parsing for the [va] driver.

    [va] with no arguments, [va help], [va -h], and [va --help] print help and
    exit 0. [va help <command>] and [va <command> --help] print per-command
    help. Unknown commands and flags get a did-you-mean suggestion; usage errors
    exit 2. *)

type command =
  | Build
  | Run
  | Dump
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
  | Package

type config = {
  command : command;
  target : Va_base.Target.t option;
  target_explicit_abi : bool;
  link_static : bool;
  cpu : string option;
  freestanding : bool;
  optimize : Va_base.Target.optimize;
  source : string option;
  paths : string list;
  lint : bool;
  stdin_path : string option;
  dump_mir : bool;
  dump_llvm : bool;
  dump_asm : bool;
  dump_builtin : bool;
  message_format : [ `Human | `Json ];
  error_limit : int;
  filter : string option;
  check_only : bool;
  lint_fix : bool;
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
  check_deps : bool;
  run_args : string list;
}

type outcome = Config of config | Help | Version | Invalid_cli

val version : string
val show : config -> string
val command_name : command -> string

val eval : unit -> outcome
(** Parse [Sys.argv], printing help/version/errors as needed. *)
