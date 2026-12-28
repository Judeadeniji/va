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

(* User module resolution (D-MOD): @import("path") relative to the importing
   file, directory modules via index.va, cycles rejected. Stdlib short names
   stay with the checker surface table (packages paused). *)
let decode_import_literal text =
  let n = String.length text in
  if n >= 2 && text.[0] = '"' && text.[n - 1] = '"' then
    Some (String.sub text 1 (n - 2))
  else None

let imports_of_source target source =
  let file, _ = Va_syntax.Parser.parse_file_recover target source in
  List.filter_map
    (fun (item : Va_syntax.Ast.item) ->
      match item.idesc with
      | Va_syntax.Ast.Item_binding
          {
            binit =
              Some
                {
                  Va_syntax.Ast.edesc =
                    Va_syntax.Ast.Expr_intrinsic
                      ( { Va_syntax.Ast.name = "import"; _ },
                        [
                          {
                            Va_syntax.Ast.edesc = Va_syntax.Ast.Expr_literal lit;
                            _;
                          };
                        ] );
                  _;
                };
            _;
          } ->
          decode_import_literal lit.ltext
      | _ -> None)
    file.fitems

let resolve_import_path ~from_file literal =
  let dir = Filename.dirname from_file in
  let candidates =
    [
      Filename.concat dir literal;
      Filename.concat dir (literal ^ ".va");
      Filename.concat (Filename.concat dir literal) "index.va";
    ]
  in
  List.find_opt
    (fun p -> Sys.file_exists p && not (Sys.is_directory p))
    candidates

let rename_mir_module prefix (m : Va_mir.Mir.module_) : Va_mir.Mir.module_ =
  let module Mir = Va_mir.Mir in
  let qualify name =
    if String.starts_with ~prefix:"init." name then
      "init." ^ prefix ^ "." ^ String.sub name 5 (String.length name - 5)
    else prefix ^ "." ^ name
  in
  let rewrite_instr (instr : Mir.instr) : Mir.instr =
    let idesc =
      match instr.Mir.idesc with
      | Mir.Fn_ref [ name ] -> Mir.Fn_ref [ prefix; name ]
      | Mir.Global_ref [ name ] -> Mir.Global_ref [ prefix; name ]
      | other -> other
    in
    { instr with Mir.idesc }
  in
  {
    Mir.mfns =
      List.map
        (fun (fn : Mir.fn) ->
          if fn.Mir.fextern <> None || fn.Mir.fname = "decl" then fn
          else
            {
              fn with
              Mir.fname = qualify fn.Mir.fname;
              fblocks =
                List.map
                  (fun (b : Mir.block) ->
                    {
                      b with
                      Mir.binstrs = List.map rewrite_instr b.Mir.binstrs;
                    })
                  fn.Mir.fblocks;
            })
        m.Mir.mfns;
    mglobals =
      List.map
        (fun (g : Mir.global) ->
          { g with Mir.gname = prefix ^ "." ^ g.Mir.gname })
        m.Mir.mglobals;
    mdecls = m.Mir.mdecls;
  }

let merge_mir modules : Va_mir.Mir.module_ =
  let module Mir = Va_mir.Mir in
  {
    Mir.mfns = List.concat_map (fun m -> m.Mir.mfns) modules;
    mglobals = List.concat_map (fun m -> m.Mir.mglobals) modules;
    mdecls = List.concat_map (fun m -> m.Mir.mdecls) modules;
  }

let rec load_hir ?config ~(target : Target.t) ~visited ~file source =
  if List.mem file visited then
    Error
      (Printf.sprintf "error[E0203]: import cycle involving %s (D-MOD)" file)
  else
    let literals = imports_of_source target source in
    let rec load_imports acc = function
      | [] -> Ok (List.rev acc)
      | literal :: rest -> (
          match resolve_import_path ~from_file:file literal with
          | None -> load_imports acc rest (* stdlib surface name *)
          | Some path -> (
              match read_source path with
              | Error msg -> Error msg
              | Ok dep_source -> (
                  match
                    load_hir ?config ~target ~visited:(file :: visited)
                      ~file:path dep_source
                  with
                  | Error _ as e -> e
                  | Ok (dep_hir, dep_mirs) ->
                      load_imports ((literal, dep_hir, dep_mirs) :: acc) rest)))
    in
    match load_imports [] literals with
    | Error _ as e -> e
    | Ok deps -> (
        let imports = List.map (fun (lit, hir, _) -> (lit, hir)) deps in
        match Va_hir.lower_module_with_imports ~target ~imports source with
        | Error diags -> Error (format_diagnostics ?config ~file ~source diags)
        | Ok hir -> (
            match Va_mir.lower_module_with_warnings ~target hir with
            | Error diags ->
                Error (format_diagnostics ?config ~file ~source diags)
            | Ok (mir, warnings) ->
                List.iter
                  (fun d -> prerr_endline ("warning: " ^ Diagnostic.show d))
                  warnings;
                let dep_mirs =
                  List.concat_map
                    (fun (lit, _, mirs) ->
                      List.map (rename_mir_module lit) mirs)
                    deps
                in
                Ok (hir, dep_mirs @ [ mir ])))

and read_source path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error msg -> Error msg

let compile_source ?config ?(file = "<input>") ~(target : Target.t) source =
  match load_hir ?config ~target ~visited:[] ~file source with
  | Error _ as e -> e
  | Ok (hir, mirs) -> (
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
        let ir = Va_codegen.emit_module ~target (merge_mir mirs) in
        match Va_codegen.check_llvm_ir ir with
        | Error msg -> Error msg
        | Ok () -> Ok ir)

let default_output () = if Sys.win32 then "a.exe" else "a.out"

let fail msg =
  if
    String.starts_with ~prefix:"error" msg || String.starts_with ~prefix:"{" msg
  then prerr_endline msg
  else prerr_endline ("error: " ^ msg);
  exit 1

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
