open Cmdliner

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
  | Lsp
  | Fix
  | Add
  | Remove
  | Update
  | Publish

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
}

type outcome = Config of config | Help | Version | Invalid_cli

let target_conv : Va_base.Target.t Arg.conv =
  Arg.Conv.make ~docv:"ARCH-OS"
    ~parser:(fun s ->
      match Va_base.Target.parse s with
      | Some t -> Ok t
      | None ->
          Error (Printf.sprintf "invalid target %S (expected <arch>-<os>)" s))
    ~pp:(fun ppf t -> Format.pp_print_string ppf (Va_base.Target.show t))
    ()

let mode_conv : Va_base.Target.mode Arg.conv =
  Arg.enum
    [
      ("debug", Va_base.Target.Debug);
      ("release_safe", Va_base.Target.Release_safe);
      ("release-safe", Va_base.Target.Release_safe);
      ("release_fast", Va_base.Target.Release_fast);
      ("release-fast", Va_base.Target.Release_fast);
      ("release_small", Va_base.Target.Release_small);
      ("release-small", Va_base.Target.Release_small);
    ]

let command_conv : command Arg.conv =
  Arg.enum
    [
      ("build", Build);
      ("run", Run);
      ("dump", Dump_ir);
      ("lex", Lex);
      ("check", Check);
      ("explain", Explain);
      ("test", Test);
      ("bench", Bench);
      ("fmt", Fmt);
      ("doc", Doc);
      ("lint", Lint);
      ("new", New);
      ("lsp", Lsp);
      ("fix", Fix);
      ("add", Add);
      ("remove", Remove);
      ("update", Update);
      ("publish", Publish);
    ]

let target_opt =
  Arg.opt (Arg.some' target_conv) None
    (Arg.info [ "t"; "target" ] ~docv:"ARCH-OS"
       ~doc:"target arch-os (e.g. x86_64-linux)")

let freestanding_flag =
  Arg.flag (Arg.info [ "freestanding" ] ~doc:"freestanding build (no libc)")

let mode_opt =
  Arg.opt mode_conv Va_base.Target.Debug
    (Arg.info [ "mode" ] ~docv:"MODE"
       ~doc:"debug|release_safe|release_fast|release_small")

let command_arg =
  Arg.pos 0 command_conv Build
    (Arg.info [] ~docv:"COMMAND"
       ~doc:
         "build | run | dump | lex | check | explain | test | bench | fmt | \
          doc | lint | new | lsp | fix | add | remove | update | publish")

let source_arg =
  Arg.pos 1 (Arg.some Arg.string) None
    (Arg.info [] ~docv:"ENTRY"
       ~doc:
         "entry .va file; optional for build/run/check/test/bench, \
          which           default to the package entry (va.toml `entry`, else \
          src/main.va)")

let extra_arg =
  Arg.pos 2 (Arg.some Arg.string) None
    (Arg.info [] ~docv:"EXTRA" ~doc:"extra argument (va add NAME PATH)")

let message_format_opt =
  Arg.opt
    (Arg.enum [ ("human", `Human); ("json", `Json) ])
    `Human
    (Arg.info [ "message-format" ] ~docv:"FORMAT"
       ~doc:"diagnostic format: human|json")

let error_limit_opt =
  Arg.opt Arg.int 20
    (Arg.info [ "error-limit" ] ~docv:"N"
       ~doc:"stop after N errors; 0 means unlimited")

let filter_opt =
  Arg.opt (Arg.some Arg.string) None
    (Arg.info [ "filter" ] ~docv:"TEXT"
       ~doc:"only run tests/benches whose name contains TEXT")

let output_opt =
  Arg.opt (Arg.some Arg.string) None
    (Arg.info [ "o"; "output" ] ~docv:"FILE" ~doc:"output executable path")

let libs_opt =
  Arg.opt_all Arg.string []
    (Arg.info [ "l" ] ~docv:"LIB" ~doc:"link against library LIB (FFI)")

let release_safe_flag =
  Arg.flag (Arg.info [ "release-safe" ] ~doc:"release_safe mode")

let release_fast_flag =
  Arg.flag (Arg.info [ "release-fast" ] ~doc:"release_fast mode")

let release_small_flag =
  Arg.flag (Arg.info [ "release-small" ] ~doc:"release_small mode")

let check_flag =
  Arg.flag (Arg.info [ "check" ] ~doc:"verify formatting only (va fmt --check)")

let color_opt =
  Arg.opt
    (Arg.enum [ ("auto", `Auto); ("always", `Always); ("never", `Never) ])
    `Auto
    (Arg.info [ "color" ] ~docv:"WHEN"
       ~doc:"diagnostic color: auto|always|never")

let sanitize_opt =
  Arg.opt (Arg.some Arg.string) None
    (Arg.info [ "sanitize" ] ~docv:"KIND"
       ~doc:
         "enable sanitizer checks: address, leak, thread, undefined \
          (comma-separated)")

let debug_info_flag =
  Arg.flag (Arg.info [ "debug-info"; "g" ] ~doc:"emit DWARF debug info")

let warn_opt =
  Arg.opt_all Arg.string []
    (Arg.info [ "W" ] ~docv:"WARN"
       ~doc:"warning policy: -Werror, -Wno-unused, -Wno-unreachable")

let dry_run_flag =
  Arg.flag
    (Arg.info [ "dry-run" ]
       ~doc:"validate and list what would be published, without writing")

let registry_opt =
  Arg.opt (Arg.some Arg.string) None
    (Arg.info [ "registry" ] ~docv:"DIR"
       ~doc:
         "local registry directory (default: VA_REGISTRY environment variable \
          or ./registry)")

let ir_flag =
  Arg.flag
    (Arg.info [ "ir" ]
       ~doc:"dump the intermediate representation (va dump --ir SOURCE)")

let term =
  Term.(
    const
      (fun
        command
        target
        freestanding
        mode
        source
        dump_ir
        message_format
        error_limit
        filter
        check_only
        output
        libs
        release_safe
        release_fast
        release_small
        color
        sanitize
        debug_info
        warn
        extra
        dry_run
        registry
      ->
        let mode =
          if release_fast then Va_base.Target.Release_fast
          else if release_small then Va_base.Target.Release_small
          else if release_safe then Va_base.Target.Release_safe
          else mode
        in
        {
          command;
          target;
          freestanding;
          mode;
          source;
          dump_ir;
          message_format;
          error_limit;
          filter;
          check_only;
          output;
          libs;
          color;
          sanitize;
          debug_info;
          warn;
          extra;
          dry_run;
          registry;
        })
    $ Arg.value command_arg $ Arg.value target_opt
    $ Arg.value freestanding_flag
    $ Arg.value mode_opt $ Arg.value source_arg $ Arg.value ir_flag
    $ Arg.value message_format_opt
    $ Arg.value error_limit_opt $ Arg.value filter_opt $ Arg.value check_flag
    $ Arg.value output_opt $ Arg.value libs_opt
    $ Arg.value release_safe_flag
    $ Arg.value release_fast_flag
    $ Arg.value release_small_flag
    $ Arg.value color_opt $ Arg.value sanitize_opt $ Arg.value debug_info_flag
    $ Arg.value warn_opt $ Arg.value extra_arg $ Arg.value dry_run_flag
    $ Arg.value registry_opt)

let cmd = Cmd.v (Cmd.info "va" ~version:"0.1.0" ~doc:"VA compiler driver") term

let show config =
  let target_str =
    match config.target with
    | Some t -> Va_base.Target.show t
    | None -> "<host default>"
  in
  let source_str =
    match config.source with Some path -> path | None -> "<none>"
  in
  Printf.sprintf "command=%s target=%s freestanding=%b mode=%s source=%s"
    (match config.command with
    | Build -> "build"
    | Run -> "run"
    | Dump_ir -> "dump"
    | Lex -> "lex"
    | Check -> "check"
    | Explain -> "explain"
    | Test -> "test"
    | Bench -> "bench"
    | Fmt -> "fmt"
    | Doc -> "doc"
    | Lint -> "lint"
    | New -> "new"
    | Lsp -> "lsp"
    | Fix -> "fix"
    | Add -> "add"
    | Remove -> "remove"
    | Update -> "update"
    | Publish -> "publish")
    target_str config.freestanding
    (Va_base.Target.mode_to_string config.mode)
    source_str

let eval () =
  match Cmd.eval_value cmd with
  | Ok (`Ok config) -> Config config
  | Ok `Help -> Help
  | Ok `Version -> Version
  | Error (`Parse | `Term | `Exn) -> Invalid_cli
