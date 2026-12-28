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
      ("release_fast", Va_base.Target.Release_fast);
      ("release_small", Va_base.Target.Release_small);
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
       ~doc:"build | run | dump | lex | check | explain | test | bench | fmt")

let source_arg =
  Arg.pos 1 (Arg.some Arg.string) None
    (Arg.info [] ~docv:"SOURCE" ~doc:"source .va file (used by lex)")

let message_format_opt =
  Arg.opt
    (Arg.enum [ ("human", `Human); ("json", `Json) ])
    `Human
    (Arg.info [ "message-format" ] ~docv:"FORMAT"
       ~doc:"diagnostic format: human|json (D-DIA-1/D-DIA-4)")

let error_limit_opt =
  Arg.opt Arg.int 20
    (Arg.info [ "error-limit" ] ~docv:"N"
       ~doc:"stop after N errors; 0 means unlimited (D-DIA-7)")

let filter_opt =
  Arg.opt (Arg.some Arg.string) None
    (Arg.info [ "filter" ] ~docv:"TEXT"
       ~doc:"only run tests/benches whose name contains TEXT")

let check_flag =
  Arg.flag (Arg.info [ "check" ] ~doc:"verify formatting only (va fmt --check)")

let ir_flag =
  Arg.flag (Arg.info [ "ir" ] ~doc:"dump canonical MIR (va dump --ir SOURCE)")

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
      ->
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
        })
    $ Arg.value command_arg $ Arg.value target_opt
    $ Arg.value freestanding_flag
    $ Arg.value mode_opt $ Arg.value source_arg $ Arg.value ir_flag
    $ Arg.value message_format_opt
    $ Arg.value error_limit_opt $ Arg.value filter_opt $ Arg.value check_flag)

let cmd = Cmd.v (Cmd.info "va" ~doc:"VA compiler driver") term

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
    | Fmt -> "fmt")
    target_str config.freestanding
    (Va_base.Target.mode_to_string config.mode)
    source_str

let eval () =
  match Cmd.eval_value cmd with
  | Ok (`Ok config) -> Config config
  | Ok `Help -> Help
  | Ok `Version -> Version
  | Error (`Parse | `Term | `Exn) -> Invalid_cli
