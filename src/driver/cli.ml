open Cmdliner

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
  Arg.enum [ ("build", Build); ("run", Run); ("dump", Dump_ir) ]

let target_opt =
  Arg.opt (Arg.some' target_conv) None
    (Arg.info [ "t"; "target" ] ~docv:"ARCH-OS"
       ~doc:"target arch-os (e.g. x86_64-linux)")

let freestanding_flag =
  Arg.flag
    (Arg.info [ "freestanding" ] ~doc:"freestanding build (no libc)")

let mode_opt =
  Arg.opt mode_conv Va_base.Target.Debug
    (Arg.info [ "mode" ] ~docv:"MODE"
       ~doc:"debug|release_safe|release_fast|release_small")

let command_arg =
  Arg.pos 0 command_conv Build
    (Arg.info [] ~docv:"COMMAND" ~doc:"build | run | dump")

let term =
  Term.(
    const (fun command target freestanding mode ->
        { command; target; freestanding; mode })
    $ Arg.value command_arg
    $ Arg.value target_opt
    $ Arg.value freestanding_flag
    $ Arg.value mode_opt)

let cmd = Cmd.v (Cmd.info "va" ~doc:"VA compiler driver") term

let show config =
  let target_str =
    match config.target with
    | Some t -> Va_base.Target.show t
    | None -> "<host default>"
  in
  Printf.sprintf "command=%s target=%s freestanding=%b mode=%s"
    (match config.command with
    | Build -> "build"
    | Run -> "run"
    | Dump_ir -> "dump")
    target_str config.freestanding
    (Va_base.Target.mode_to_string config.mode)

let eval () =
  match Cmd.eval_value cmd with
  | Ok (`Ok config) -> Config config
  | Ok `Help -> Help
  | Ok `Version -> Version
  | Error (`Parse | `Term | `Exn) -> Invalid_cli
