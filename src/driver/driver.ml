open Va_base

let target_of_config (config : Cli.config) =
  let base =
    match config.target with Some target -> target | None -> Target.default
  in
  { base with mode = config.mode; freestanding = config.freestanding }

let format_diagnostics ?(config : Cli.config option) ?(file = "<input>")
    ?(source = "") diags =
  let diags =
    List.sort_uniq
      (fun a b ->
        compare
          ( a.Diagnostic.span.Span.start_off,
            a.Diagnostic.code,
            a.Diagnostic.message )
          ( b.Diagnostic.span.Span.start_off,
            b.Diagnostic.code,
            b.Diagnostic.message ))
      diags
  in
  let limit = match config with Some c -> c.Cli.error_limit | None -> 20 in
  let shown, truncated =
    if limit <= 0 || List.length diags <= limit then (diags, false)
    else (List.filteri (fun i _ -> i < limit) diags, true)
  in
  let render d =
    match config with
    | Some { Cli.message_format = `Json; _ } ->
        Diagnostic.render_json ~file ~source d
    | _ -> Diagnostic.render_human ~file ~source d
  in
  let body = String.concat "\n" (List.map render shown) in
  if truncated then
    body
    ^ Printf.sprintf
        "\naborting due to %d errors; pass --error-limit=0 to show all"
        (List.length diags)
  else body

let compile_source ?config ?(file = "<input>") ~(target : Target.t) source =
  match Va_hir.lower_module ~target source with
  | Error diags -> Error (format_diagnostics ?config ~file ~source diags)
  | Ok hir -> (
      let has_main =
        List.exists
          (fun (item : Va_hir.Hir.item) ->
            match item.Va_hir.Hir.idesc with
            | Va_hir.Hir.Item_fn { fname = "main"; _ } -> true
            | _ -> false)
          hir.Va_hir.Hir.mitems
      in
      if not has_main then Error "error[E0300]: no `main` function (D-RUN-1)"
      else
        match Va_mir.lower_module_with_warnings ~target hir with
        | Error diags -> Error (format_diagnostics ?config ~file ~source diags)
        | Ok (mir, warnings) -> (
            List.iter
              (fun d -> prerr_endline ("warning: " ^ Diagnostic.show d))
              warnings;
            let ir = Va_codegen.emit_module ~target mir in
            match Va_codegen.check_llvm_ir ir with
            | Error msg -> Error msg
            | Ok () -> Ok ir))

let default_output () = if Sys.win32 then "a.exe" else "a.out"

let fail msg =
  if
    String.starts_with ~prefix:"error" msg || String.starts_with ~prefix:"{" msg
  then prerr_endline msg
  else prerr_endline ("error: " ^ msg);
  exit 1

let read_source path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error msg -> Error msg

let dump_ir config =
  let target = target_of_config config in
  let source =
    match config.Cli.source with
    | None -> "fn main(): i32 { 42 }"
    | Some path -> (
        match read_source path with
        | Ok source -> source
        | Error msg -> fail msg)
  in
  match Va_hir.lower_module ~target source with
  | Error diags -> fail (format_diagnostics diags)
  | Ok hir -> (
      match Va_mir.lower_module_with_warnings ~target hir with
      | Error diags -> fail (format_diagnostics diags)
      | Ok (mir, warnings) ->
          List.iter
            (fun d -> prerr_endline ("warning: " ^ Diagnostic.show d))
            warnings;
          if Sys.getenv_opt "VA_DUMP_LLVM" = Some "1" then
            print_string (Va_codegen.emit_module ~target mir)
          else print_endline (Va_mir.Mir_pp.module_to_string mir))

let lex_source config path =
  match read_source path with
  | Error msg -> fail msg
  | Ok source -> (
      let out =
        Va_syntax.Lexer.tokenize_recover (target_of_config config) source
      in
      List.iter
        (fun (tok : Va_syntax.Token.t) ->
          print_endline (Va_syntax.Token.show tok))
        out.tokens;
      match out.diagnostics with
      | [] -> ()
      | diags ->
          List.iter
            (fun (diag : Diagnostic.t) -> prerr_endline (Diagnostic.show diag))
            diags;
          exit 1)

let build (config : Cli.config) =
  let target = target_of_config config in
  let source =
    match config.Cli.source with
    | None -> Ok "fn main(): i32 { 42 }"
    | Some path -> read_source path
  in
  let file = match config.Cli.source with Some p -> p | None -> "<input>" in
  match Result.bind source (compile_source ~config ~file ~target) with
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

let check config =
  let target = target_of_config config in
  match config.Cli.source with
  | None ->
      prerr_endline "error: va check requires a SOURCE file";
      exit 2
  | Some path -> (
      match read_source path with
      | Error msg -> fail msg
      | Ok source -> (
          match Va_hir.lower_module ~target source with
          | Error diags ->
              fail (format_diagnostics ~config ~file:path ~source diags)
          | Ok hir -> (
              match Va_mir.lower_module_with_warnings ~target hir with
              | Error diags ->
                  fail (format_diagnostics ~config ~file:path ~source diags)
              | Ok (_, warnings) ->
                  List.iter
                    (fun d ->
                      prerr_endline
                        (format_diagnostics ~config ~file:path ~source [ d ]))
                    warnings)))

let explain config =
  match config.Cli.source with
  | None ->
      prerr_endline "error: va explain requires a diagnostic CODE";
      exit 2
  | Some code -> (
      match Diagnostic.explain code with
      | Some text -> print_endline text
      | None ->
          prerr_endline ("error: unknown diagnostic code " ^ code);
          exit 1)

let run () =
  match Cli.eval () with
  | Cli.Help | Cli.Version -> exit Cmdliner.Cmd.Exit.ok
  | Cli.Invalid_cli -> exit 2 (* D-RUN-3 usage error *)
  | Cli.Config config -> (
      if config.dump_ir && config.command <> Cli.Dump_ir then
        fail "--ir is only valid with va dump";
      match config.command with
      | Cli.Build -> (
          match build config with Ok () -> () | Error msg -> fail msg)
      | Cli.Run -> (
          match build config with
          | Error msg -> fail msg
          | Ok () -> exit (run_program (default_output ())))
      | Cli.Dump_ir -> dump_ir config
      | Cli.Lex -> (
          match config.source with
          | None ->
              prerr_endline "error: va lex requires a SOURCE file";
              exit 2
          | Some path -> lex_source config path)
      | Cli.Check -> check config
      | Cli.Explain -> explain config
      | Cli.Test | Cli.Bench ->
          (* Runner mechanics land in the test/bench slice; keep CLI honest. *)
          prerr_endline "error: va test/bench runner not yet implemented";
          exit 1)
