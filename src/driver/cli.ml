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

let version = Va_base.Target.compiler_version

let command_name = function
  | Build -> "build"
  | Run -> "run"
  | Dump -> "dump"
  | Lex -> "lex"
  | Check -> "check"
  | Explain -> "explain"
  | Test -> "test"
  | Bench -> "bench"
  | Fmt -> "fmt"
  | Doc -> "doc"
  | New -> "new"
  | Init -> "init"
  | Lsp -> "lsp"
  | Fix -> "fix"
  | Add -> "add"
  | Remove -> "remove"
  | Update -> "update"
  | Publish -> "publish"
  | Completions -> "completions"
  | Env -> "env"
  | Targets -> "targets"
  | Package -> "package"

let command_of_name = function
  | "build" -> Some Build
  | "run" -> Some Run
  | "dump" -> Some Dump
  | "lex" -> Some Lex
  | "check" -> Some Check
  | "explain" -> Some Explain
  | "test" -> Some Test
  | "bench" -> Some Bench
  | "fmt" -> Some Fmt
  | "doc" -> Some Doc
  | "new" -> Some New
  | "init" -> Some Init
  | "lsp" -> Some Lsp
  | "fix" -> Some Fix
  | "add" -> Some Add
  | "remove" -> Some Remove
  | "update" -> Some Update
  | "publish" -> Some Publish
  | "completions" -> Some Completions
  | "env" -> Some Env
  | "targets" -> Some Targets
  | "package" -> Some Package
  | _ -> None

let default_config command =
  {
    command;
    target = None;
    target_explicit_abi = false;
    link_static = false;
    cpu = None;
    freestanding = false;
    optimize = Va_base.Target.Debug;
    source = None;
    paths = [];
    lint = false;
    stdin_path = None;
    dump_mir = false;
    dump_llvm = false;
    dump_asm = false;
    dump_builtin = false;
    message_format = `Human;
    error_limit = 20;
    filter = None;
    check_only = false;
    lint_fix = false;
    output = None;
    libs = [];
    color = `Auto;
    sanitize = None;
    debug_info = false;
    warn = [];
    extra = None;
    dry_run = false;
    registry = None;
    verbose = false;
    quiet = false;
    check_deps = false;
    run_args = [];
  }

let show config =
  Printf.sprintf "command=%s source=%s"
    (command_name config.command)
    (Option.value config.source ~default:"<none>")

(* Flag table: canonical name, takes a value. *)
let value_flags =
  [
    "color";
    "message-format";
    "target";
    "cpu";
    "mode";
    "sanitize";
    "error-limit";
    "output";
    "filter";
    "registry";
    "lib";
    "warn";
    "stdin-path";
  ]

let bool_flags =
  [
    "verbose";
    "quiet";
    "check-deps";
    "json";
    "release-safe";
    "release-fast";
    "release-small";
    "freestanding";
    "static";
    "debug-info";
    "check";
    "lint";
    "fix";
    "dry-run";
    "mir";
    "llvm";
    "asm";
    "builtin";
    "help";
    "version";
  ]

let canonical_flag = function
  | "t" -> Some "target"
  | "o" -> Some "output"
  | "l" -> Some "lib"
  | "g" -> Some "debug-info"
  | "v" -> Some "verbose"
  | "q" -> Some "quiet"
  | "h" -> Some "help"
  | "llvm-ir" -> Some "llvm"
  | "V" -> Some "version"
  | name when List.mem name value_flags || List.mem name bool_flags -> Some name
  | _ -> None

exception Usage of string

let usage_error message = raise (Usage message)

let apply_flag config name value =
  let need_value () =
    match value with
    | Some v -> v
    | None -> usage_error ("option --" ^ name ^ " needs a value")
  in
  match name with
  | "color" -> (
      match need_value () with
      | "auto" -> { config with color = `Auto }
      | "always" | "on" -> { config with color = `Always }
      | "never" | "off" -> { config with color = `Never }
      | other ->
          usage_error
            ("invalid --color value `" ^ other
           ^ "`: expected auto, on, off, always, or never"))
  | "message-format" -> (
      match need_value () with
      | "human" -> { config with message_format = `Human }
      | "json" -> { config with message_format = `Json }
      | other ->
          usage_error
            ("invalid --message-format value `" ^ other
           ^ "`: expected human or json"))
  | "json" -> { config with message_format = `Json }
  | "verbose" -> { config with verbose = true }
  | "quiet" -> { config with quiet = true }
  | "check-deps" -> { config with check_deps = true }
  | "target" -> (
      let value = need_value () in
      match Va_base.Target.parse_partial value with
      | Some (arch, os, abi) ->
          let target =
            Va_base.Target.make ~arch ~os
              ~abi:
                (match abi with
                | Some abi -> abi
                | None -> Va_base.Target.default_abi os)
          in
          {
            config with
            target = Some target;
            target_explicit_abi = abi <> None;
          }
      | None ->
          usage_error
            ("invalid --target value `" ^ value
           ^ "`: expected <arch>-<os> or <arch>-<os>-<abi>, for \
              example               x86_64-linux, x86_64-linux-gnu, or \
              wasm32-wasi. Run `va               targets` to list them"))
  | "mode" -> (
      match need_value () with
      | "debug" -> { config with optimize = Va_base.Target.Debug }
      | "release-safe" | "release_safe" ->
          { config with optimize = Va_base.Target.Release_safe }
      | "release-fast" | "release_fast" ->
          { config with optimize = Va_base.Target.Release_fast }
      | "release-small" | "release_small" ->
          { config with optimize = Va_base.Target.Release_small }
      | other ->
          usage_error
            ("invalid --mode value `" ^ other
           ^ "`: expected debug, release-safe, release-fast, or release-small"))
  | "release-safe" -> { config with optimize = Va_base.Target.Release_safe }
  | "release-fast" -> { config with optimize = Va_base.Target.Release_fast }
  | "release-small" -> { config with optimize = Va_base.Target.Release_small }
  | "cpu" ->
      let value = need_value () in
      let plain c =
        (c >= 'a' && c <= 'z')
        || (c >= 'A' && c <= 'Z')
        || (c >= '0' && c <= '9')
        || c = '-' || c = '_' || c = '.' || c = '+'
      in
      if value = "" || not (String.for_all plain value) then
        usage_error
          ("invalid --cpu value `" ^ value
         ^ "`: expected a CPU name such as generic, x86-64-v3, or native. "
         ^ "The default is the portable baseline for the target; native "
         ^ "and x86-64-v3 are opt-ins because the binary then needs that CPU")
      else { config with cpu = Some value }
  | "freestanding" -> { config with freestanding = true }
  | "static" -> { config with link_static = true }
  | "sanitize" -> { config with sanitize = Some (need_value ()) }
  | "debug-info" -> { config with debug_info = true }
  | "lib" -> { config with libs = config.libs @ [ need_value () ] }
  | "warn" ->
      let value = need_value () in
      let family =
        List.fold_left
          (fun acc prefix ->
            match acc with
            | Some _ -> acc
            | None ->
                if String.starts_with ~prefix value then
                  Some
                    (String.sub value (String.length prefix)
                       (String.length value - String.length prefix))
                else None)
          None
          [ "no-"; "allow-"; "warn-"; "deny-"; "forbid-" ]
        |> Option.value ~default:value
      in
      if value = "error" || Va_base.Lint_family.is_known_name family then
        { config with warn = config.warn @ [ value ] }
      else
        usage_error
          ("unknown warning family `" ^ family ^ "` in -W" ^ value
         ^ ". Known families: "
          ^ String.concat ", " Va_base.Lint_family.names
          ^ ", plus error. For example -Wnaming, -Wno-unused,              \
             -Wdeny-shadow, or -Werror")
  | "error-limit" -> (
      let value = need_value () in
      match int_of_string_opt value with
      | Some n when n >= 0 -> { config with error_limit = n }
      | _ ->
          usage_error
            ("invalid --error-limit value `" ^ value
           ^ "`: expected a number, 0 for no limit"))
  | "output" -> { config with output = Some (need_value ()) }
  | "filter" -> { config with filter = Some (need_value ()) }
  | "check" -> { config with check_only = true }
  | "lint" -> { config with lint = true }
  | "stdin-path" -> { config with stdin_path = Some (need_value ()) }
  | "fix" -> { config with lint_fix = true }
  | "dry-run" -> { config with dry_run = true }
  | "registry" -> { config with registry = Some (need_value ()) }
  | "mir" | "llvm" | "asm" | "builtin" -> (
      let chosen =
        (if config.dump_mir then 1 else 0)
        + (if config.dump_llvm then 1 else 0)
        + (if config.dump_asm then 1 else 0)
        + if config.dump_builtin then 1 else 0
      in
      if chosen > 0 then
        usage_error
          "choose only one of --mir, --llvm, --asm, or --builtin for `va dump`"
      else
        match name with
        | "mir" -> { config with dump_mir = true }
        | "llvm" -> { config with dump_llvm = true }
        | "asm" -> { config with dump_asm = true }
        | _ -> { config with dump_builtin = true })
  | "help" | "version" -> config
  | _ -> usage_error ("unknown option --" ^ name)

let color_of_args args =
  (* Pre-scan so help/errors honor --color wherever it appears. *)
  let rec go = function
    | [] -> `Auto
    | ("--color=always" | "--color=on") :: _ -> `Always
    | ("--color=never" | "--color=off") :: _ -> `Never
    | "--color" :: ("always" | "on") :: _ -> `Always
    | "--color" :: ("never" | "off") :: _ -> `Never
    | _ :: rest -> go rest
  in
  go args

let print_help color_choice topic =
  let on = Driver_style.enabled color_choice Unix.stdout in
  match topic with
  | None -> print_string (Cli_help.render_main ~color:on)
  | Some name -> (
      match Cli_help.find name with
      | Some info -> print_string (Cli_help.render_command ~color:on info)
      | None ->
          let err_on = Driver_style.enabled color_choice Unix.stderr in
          prerr_endline
            (Driver_style.error err_on "error:"
            ^ " unknown command `" ^ name ^ "`"
            ^
            match name with
            | "lint" -> ". Lint findings live behind `va check --lint`"
            | "fix" ->
                ". Verified fixes live behind `va check --fix`; formatting is \
                 `va fmt`"
            | _ -> (
                match
                  Cli_help.suggest name
                    (List.map
                       (fun (c : Cli_help.command_info) -> c.name)
                       Cli_help.commands)
                with
                | Some suggestion -> ". Did you mean `" ^ suggestion ^ "`?"
                | None -> ""));
          print_string (Cli_help.render_main ~color:on);
          exit 2)

let parse args =
  let color_choice = color_of_args args in
  let err_on = Driver_style.enabled color_choice Unix.stderr in
  try
    (* Split run args after -- (only meaningful for va run). *)
    let rec split acc = function
      | [] -> (List.rev acc, [])
      | "--" :: rest -> (List.rev acc, rest)
      | arg :: rest -> split (arg :: acc) rest
    in
    let args, run_args = split [] args in
    (* Global flags may surround help/version: va --color=always help,
       va help --color=always, va -V --color=never. *)
    let stripped =
      List.filter
        (fun arg ->
          not
            (String.starts_with ~prefix:"--color" arg
            || arg = "--verbose" || arg = "--quiet" || arg = "-v" || arg = "-q"
            ))
        args
    in
    match stripped with
    | [] ->
        print_help color_choice None;
        Help
    | [ ("-h" | "--help" | "help") ] ->
        print_help color_choice None;
        Help
    | [ ("-V" | "--version" | "version") ] ->
        Printf.printf "va %s\n" version;
        Version
    | "help" :: ("-h" | "--help") :: _ ->
        print_help color_choice (Some "help");
        Help
    | "version" :: ("-h" | "--help") :: _ ->
        print_help color_choice (Some "version");
        Help
    | "help" :: topic :: _ ->
        print_help color_choice (Some topic);
        Help
    | _ ->
        (* Flags may precede the command (va --check fmt file). *)
        let rec find_command pre = function
          | [] -> (List.rev pre, None, [])
          | arg :: rest -> (
              match command_of_name arg with
              | Some command -> (List.rev pre, Some command, rest)
              | None ->
                  if String.starts_with ~prefix:"-" arg then
                    find_command (arg :: pre) rest
                  else (List.rev pre, None, arg :: rest))
        in
        let pre, command, rest = find_command [] args in
        let command, rest =
          match (command, rest) with
          | Some command, rest -> (command, rest)
          | None, first :: _ when Filename.check_suffix first ".va" ->
              (Build, rest)
          | None, first :: _ ->
              let suggestion =
                Cli_help.suggest first
                  (List.map
                     (fun (c : Cli_help.command_info) -> c.name)
                     Cli_help.commands)
              in
              print_help color_choice None;
              flush stdout;
              usage_error
                ("unknown command `" ^ first ^ "`"
                ^
                match first with
                | "lint" -> ". Lint findings live behind `va check --lint`"
                | "fix" ->
                    ". Verified fixes live behind `va check --fix`; formatting \
                     is `va fmt`"
                | _ -> (
                    match suggestion with
                    | Some s -> ". Did you mean `" ^ s ^ "`?"
                    | None -> ""))
          | None, [] ->
              (* Only flags: va --verbose builds the package entry. *)
              (Build, [])
        in
        let info = Option.get (Cli_help.find (command_name command)) in
        if List.mem "-h" (pre @ rest) || List.mem "--help" (pre @ rest) then (
          print_help color_choice (Some (command_name command));
          Help)
        else if List.mem "-V" (pre @ rest) || List.mem "--version" (pre @ rest)
        then (
          Printf.printf "va %s\n" version;
          Version)
        else
          let config = ref (default_config command) in
          let positionals = ref [] in
          let rec consume = function
            | [] -> ()
            | arg :: rest ->
                if String.starts_with ~prefix:"--" arg then (
                  let body = String.sub arg 2 (String.length arg - 2) in
                  let name, inline_value =
                    match String.index_opt body '=' with
                    | Some i ->
                        ( String.sub body 0 i,
                          Some
                            (String.sub body (i + 1)
                               (String.length body - i - 1)) )
                    | None -> (body, None)
                  in
                  match canonical_flag name with
                  | None ->
                      let removed =
                        match name with
                        | "ir" -> Some "Use `va dump --mir` instead"
                        | "emit-llvm-ir" | "no-emit-llvm-ir" ->
                            Some "Use `va dump --llvm` instead"
                        | "emit-asm" | "no-emit-asm" ->
                            Some "Use `va dump --asm` instead"
                        | "emit-docs" | "no-emit-docs" ->
                            Some "Use `va doc` instead"
                        | "emit-bin" | "no-emit-bin" ->
                            Some
                              "Use `va build` for an executable, or `va \
                               dump`                                for MIR, \
                               LLVM IR, or assembly"
                        | _ -> None
                      in
                      let suggestion =
                        Cli_help.suggest name Cli_help.all_flags
                      in
                      usage_error
                        ("unknown option --" ^ name ^ " for `va "
                       ^ command_name command ^ "`"
                        ^
                        match removed with
                        | Some hint -> ". " ^ hint
                        | None -> (
                            match suggestion with
                            | Some s -> ". Did you mean --" ^ s ^ "?"
                            | None -> ""))
                  | Some canonical ->
                      (if
                         (not (List.mem canonical info.flags))
                         && canonical <> "json"
                       then
                         let hint =
                           match canonical with
                           | "check" ->
                               ". --check means would-change and belongs to \
                                `va fmt`; warnings failing a check is -Werror"
                           | "lint" ->
                               ". Lint findings live behind `va check --lint`"
                           | "fix" ->
                               ". Verified fixes live behind `va check --fix`"
                           | "dry-run" ->
                               ". --dry-run belongs to `va check --fix` and \
                                `va publish`; `va fmt --check` previews \
                                formatting"
                           | "stdin-path" ->
                               ". --stdin-path names stdin source for `va \
                                check -`"
                           | _ -> ". Try `va help " ^ command_name command ^ "`"
                         in
                         ignore
                           (usage_error
                              ("option --" ^ canonical
                             ^ " does not apply to `va " ^ command_name command
                             ^ "`" ^ hint)
                             : unit));
                      let value, rest =
                        if List.mem canonical value_flags then
                          match inline_value with
                          | Some v -> (Some v, rest)
                          | None -> (
                              match rest with
                              | value :: rest -> (Some value, rest)
                              | [] ->
                                  usage_error
                                    ("option --" ^ canonical
                                   ^ " needs a value, for example --"
                                   ^ canonical ^ "=<value>"))
                        else (inline_value, rest)
                      in
                      config := apply_flag !config canonical value;
                      consume rest)
                else if String.starts_with ~prefix:"-" arg && arg <> "-" then
                  (* Short flags: -o FILE, -oFILE, -Werror, -Wno-unused,
                     -g, -v, -q, combined booleans like -gq. *)
                  let body = String.sub arg 1 (String.length arg - 1) in
                  let rec shorts i rest =
                    if i >= String.length body then consume rest
                    else
                      let letter = String.make 1 body.[i] in
                      if letter = "W" then (
                        let value =
                          String.sub body (i + 1) (String.length body - i - 1)
                        in
                        if value = "" then
                          usage_error
                            "option -W needs a value, for example -Werror";
                        config := apply_flag !config "warn" (Some value);
                        consume rest)
                      else if letter = "l" then (
                        let attached =
                          String.sub body (i + 1) (String.length body - i - 1)
                        in
                        let value, rest =
                          if attached <> "" then (attached, rest)
                          else
                            match rest with
                            | value :: rest -> (value, rest)
                            | [] -> usage_error "option -l needs a library name"
                        in
                        config := apply_flag !config "lib" (Some value);
                        consume rest)
                      else
                        match canonical_flag letter with
                        | None ->
                            usage_error
                              ("unknown option -" ^ letter ^ " for `va "
                             ^ command_name command ^ "`")
                        | Some canonical ->
                            if not (List.mem canonical info.flags) then
                              usage_error
                                ("option -" ^ letter ^ " does not apply to `va "
                               ^ command_name command ^ "`. Try `va help "
                               ^ command_name command ^ "`");
                            if List.mem canonical value_flags then (
                              let attached =
                                String.sub body (i + 1)
                                  (String.length body - i - 1)
                              in
                              let value, rest =
                                if attached <> "" then (attached, rest)
                                else
                                  match rest with
                                  | value :: rest -> (value, rest)
                                  | [] ->
                                      usage_error
                                        ("option -" ^ letter ^ " needs a value")
                              in
                              config :=
                                apply_flag !config canonical (Some value);
                              consume rest)
                            else (
                              config := apply_flag !config canonical None;
                              shorts (i + 1) rest)
                  in
                  shorts 0 rest
                else (
                  positionals := arg :: !positionals;
                  consume rest)
          in
          consume (pre @ rest);
          let positionals = List.rev !positionals in
          if List.length positionals < info.min_args then
            usage_error
              ("`va " ^ command_name command ^ "` needs " ^ info.arg_name
             ^ ".\nUsage: " ^ info.usage ^ "\nExample: " ^ List.hd info.examples
              );
          if List.length positionals > info.max_args then
            usage_error
              ("too many arguments for `va " ^ command_name command
             ^ "`.\nUsage: " ^ info.usage);
          if run_args <> [] && command <> Run then
            usage_error
              ("arguments after -- are only forwarded by `va run`.\nUsage: "
             ^ info.usage);
          let config =
            {
              !config with
              source = List.nth_opt positionals 0;
              paths = positionals;
              extra = List.nth_opt positionals 1;
              run_args;
            }
          in
          Config config
  with Usage message ->
    prerr_endline (Driver_style.error err_on "error:" ^ " " ^ message);
    prerr_endline
      (Driver_style.dim err_on "Try `va help` for the list of commands.");
    Invalid_cli

let eval () =
  let args = List.tl (Array.to_list Sys.argv) in
  parse args
