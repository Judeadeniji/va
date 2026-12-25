open Va_base

let target_of_config (config : Cli.config) =
  let base =
    match config.target with Some target -> target | None -> Target.default
  in
  { base with mode = config.mode; freestanding = config.freestanding }

let format_diagnostics diags =
  String.concat "; " (List.map Diagnostic.show diags)

let compile_stub ~(target : Target.t) =
  let source = "fn main() -> int { 42 }" in
  match Va_hir.lower_module ~target source with
  | Error diags -> Error (format_diagnostics diags)
  | Ok hir -> (
      match Va_mir.lower_module ~target hir with
      | Error diags -> Error (format_diagnostics diags)
      | Ok mir -> (
          let ir = Va_codegen.emit_module ~target mir in
          match Va_codegen.check_llvm_ir ir with
          | Error msg -> Error msg
          | Ok () -> Ok ir))

let default_output () = if Sys.win32 then "a.exe" else "a.out"

let build (config : Cli.config) =
  let target = target_of_config config in
  match compile_stub ~target with
  | Error _ as err -> err
  | Ok llvm_ir ->
      let output = default_output () in
      Llvm_toolchain.build ~target ~llvm_ir ~output

let run_program path =
  let absolute = Filename.concat (Sys.getcwd ()) path in
  try
    let pid =
      Unix.create_process absolute [| absolute |] Unix.stdin Unix.stdout
        Unix.stderr
    in
    match snd (Unix.waitpid [] pid) with
    | Unix.WEXITED code -> code
    | Unix.WSIGNALED signal -> 128 + signal
    | Unix.WSTOPPED signal -> 128 + signal
  with Unix.Unix_error (err, _, _) ->
    prerr_endline
      ("error: failed to run " ^ path ^ ": " ^ Unix.error_message err);
    1

let fail msg =
  prerr_endline ("error: " ^ msg);
  exit 1

let run () =
  match Cli.eval () with
  | Cli.Help | Cli.Version -> exit Cmdliner.Cmd.Exit.ok
  | Cli.Invalid_cli -> exit Cmdliner.Cmd.Exit.cli_error
  | Cli.Config config -> (
      match config.command with
      | Cli.Build -> (
          match build config with Ok () -> () | Error msg -> fail msg)
      | Cli.Run -> (
          match build config with
          | Error msg -> fail msg
          | Ok () -> exit (run_program (default_output ())))
      | Cli.Dump_ir -> print_endline (Cli.show config))
