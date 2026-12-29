open Va_base

let target_of_config (config : Cli.config) =
  let base =
    match config.target with Some target -> target | None -> Target.default
  in
  { base with mode = config.mode; freestanding = config.freestanding }

let canonical_path path =
  try Unix.realpath path with Unix.Unix_error _ -> path

let rec load_hir ?config ~(target : Target.t) ~visited ~file source =
  if List.mem file visited then
    Error
      (Printf.sprintf
         "error[E0203]: these files import each other in a circle involving \
          %s. Break the circle by moving the shared code into a third file"
         file)
  else
    let literals = Driver_modules.imports_of_source target source in
    let rec load_imports acc = function
      | [] -> Ok (List.rev acc)
      | literal :: rest -> (
          match Driver_modules.import_error ~target ~from_file:file literal with
          | Some msg -> Error msg
          | None -> (
              match
                match
                  Driver_modules.resolve_import_path ~from_file:file literal
                with
                | Some _ as p -> p
                | None ->
                    Driver_modules.resolve_manifest_import ~target
                      ~from_file:file literal
              with
              | None ->
                  if List.mem literal Driver_modules.stdlib_names then
                    load_imports acc rest
                  else
                    Error
                      (match
                         Driver_modules.import_error ~target ~from_file:file
                           literal
                       with
                      | Some msg -> msg
                      | None ->
                          Printf.sprintf
                            "error[E0202]: unknown import \"%s\" from %s: no \
                             such file, manifest dependency, or stdlib \
                             package. Check the path, or declare it in va.toml"
                            literal file)
              | Some path -> (
                  match read_source path with
                  | Error msg -> Error msg
                  | Ok dep_source -> (
                      match
                        load_hir ?config ~target ~visited:(file :: visited)
                          ~file:path dep_source
                      with
                      | Error _ as e -> e
                      | Ok (dep_hir, dep_mirs, dep_imports) ->
                          load_imports
                            ((literal, path, dep_hir, dep_mirs, dep_imports)
                            :: acc)
                            rest))))
    in
    match load_imports [] literals with
    | Error _ as e -> e
    | Ok deps -> (
        let imports =
          List.concat_map
            (fun (lit, path, hir, _, transitive) ->
              (lit, path, hir) :: transitive)
            deps
        in
        match
          Va_hir.lower_module_with_imports ~target
            ~imports:
              (List.map
                 (fun (lit, path, hir) ->
                   ( lit,
                     canonical_path path,
                     Driver_modules.package_identity file
                     = Driver_modules.package_identity path,
                     hir ))
                 imports)
            source
        with
        | Error diags ->
            Error (Driver_diag.format_diagnostics ?config ~file ~source diags)
        | Ok hir -> (
            match Va_mir.lower_module_with_warnings ~target hir with
            | Error diags ->
                Error
                  (Driver_diag.format_diagnostics ?config ~file ~source diags)
            | Ok (mir, warnings) -> (
                let is_root =
                  match config with
                  | Some c -> c.Cli.source = Some file
                  | None -> visited = []
                in
                let all_warnings =
                  hir.Va_hir.Hir.mwarnings @ warnings
                  @
                  if is_root then Driver_unused.unused_warnings target source
                  else []
                in
                let kept, promoted =
                  Driver_diag.apply_warning_policy config all_warnings
                in
                if kept <> [] then
                  prerr_endline
                    (Driver_diag.format_diagnostics ?config ~file ~source kept);
                if promoted then
                  Error
                    (Driver_diag.format_diagnostics ?config ~file ~source kept
                    ^ "\nerror: warnings promoted to errors by -Werror")
                else
                  let canonical = canonical_path in
                  let dep_mirs =
                    List.concat_map
                      (fun (_, path, _, mirs, _) ->
                        List.map
                          (Driver_merge.rename_mir_module (canonical path))
                          mirs)
                      deps
                  in
                  (* Imported type declarations join the root module so MIR
                   and codegen see struct/enum layouts. *)
                  (* Declarations are qualified by canonical defining
                     path and deduplicated on that identity, so
                     same-name types from different files both survive
                     with their own layouts. Transitive declarations
                     arrive already qualified in each dependency. *)
                  let dep_decls =
                    Driver_merge.dedup_by
                      (fun (item : Va_hir.Hir.item) ->
                        match item.Va_hir.Hir.idesc with
                        | Va_hir.Hir.Item_struct { sname; _ } -> sname
                        | Va_hir.Hir.Item_enum { ename; _ } -> ename
                        | Va_hir.Hir.Item_type_alias { tname; _ } -> tname
                        | _ -> "")
                      (List.concat_map
                         (fun (_, path, dep_hir, _, _) ->
                           let type_names =
                             List.filter_map
                               (fun (m : Va_hir.Hir.member) ->
                                 match m.Va_hir.Hir.mem_kind with
                                 | Va_hir.Hir.Member_struct _
                                 | Va_hir.Hir.Member_enum _
                                 | Va_hir.Hir.Member_alias ->
                                     Some m.Va_hir.Hir.mem_name
                                 | Va_hir.Hir.Member_fn
                                 | Va_hir.Hir.Member_binding _ ->
                                     None)
                               dep_hir.Va_hir.Hir.mexports
                           in
                           List.filter_map
                             (fun (item : Va_hir.Hir.item) ->
                               match item.Va_hir.Hir.idesc with
                               | Va_hir.Hir.Item_struct _
                               | Va_hir.Hir.Item_enum _
                               | Va_hir.Hir.Item_type_alias _ ->
                                   Some
                                     (Driver_merge.qualify_decl_item
                                        (canonical path) type_names item)
                               | _ -> None)
                             dep_hir.Va_hir.Hir.mitems)
                         deps)
                  in
                  let hir =
                    {
                      hir with
                      Va_hir.Hir.mitems = dep_decls @ hir.Va_hir.Hir.mitems;
                    }
                  in
                  (* Re-lower root MIR with layouts present. *)
                  match Va_mir.lower_module_with_warnings ~target hir with
                  | Error diags ->
                      Error
                        (Driver_diag.format_diagnostics ?config ~file ~source
                           diags)
                  | Ok (mir, _) ->
                      let rewrite_refs (m : Va_mir.Mir.module_) =
                        let module Mir = Va_mir.Mir in
                        let map_path = function
                          | lit :: rest -> (
                              match
                                List.find_opt (fun (l, _, _) -> l = lit) imports
                              with
                              | Some (_, path, _) -> canonical path :: rest
                              | None -> lit :: rest)
                          | [] -> []
                        in
                        {
                          m with
                          Mir.mfns =
                            List.map
                              (fun (fn : Mir.fn) ->
                                {
                                  fn with
                                  Mir.fblocks =
                                    List.map
                                      (fun (b : Mir.block) ->
                                        {
                                          b with
                                          Mir.binstrs =
                                            List.map
                                              (fun (instr : Mir.instr) ->
                                                let idesc =
                                                  match instr.Mir.idesc with
                                                  | Mir.Fn_ref path ->
                                                      Mir.Fn_ref (map_path path)
                                                  | Mir.Global_ref path ->
                                                      Mir.Global_ref
                                                        (map_path path)
                                                  | other -> other
                                                in
                                                { instr with Mir.idesc })
                                              b.Mir.binstrs;
                                        })
                                      fn.Mir.fblocks;
                                })
                              m.Mir.mfns;
                        }
                      in
                      Ok (hir, dep_mirs @ [ rewrite_refs mir ], imports))))

and read_source path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error msg -> Error msg

let sanitize_set (config : Cli.config) =
  match config.Cli.sanitize with
  | None -> []
  | Some text -> String.split_on_char ',' text |> List.map String.trim

let validate_sanitize (config : Cli.config) =
  List.iter
    (fun kind ->
      match kind with
      | "address" | "leak" | "undefined" | "thread" -> ()
      | other ->
          prerr_endline
            ("error: unknown sanitizer `" ^ other
           ^ "`. Known sanitizers: address, leak, undefined, thread \
              (comma-separated, for example --sanitize address,leak)");
          exit 2)
    (sanitize_set config)

let compile_source ?config ?(file = "<input>") ~(target : Target.t) source =
  match load_hir ?config ~target ~visited:[] ~file source with
  | Error _ as e -> e
  | Ok (hir, mirs, _imports) -> (
      let has_main =
        List.exists
          (fun (item : Va_hir.Hir.item) ->
            match item.Va_hir.Hir.idesc with
            | Va_hir.Hir.Item_fn { fname = "main"; _ } -> true
            | _ -> false)
          hir.Va_hir.Hir.mitems
      in
      if not has_main then Error "error[E0300]: no `main` function"
      else
        let merged = Driver_merge.merge_mir mirs in
        let debug_info =
          match config with
          | Some c -> c.Cli.debug_info || c.Cli.mode = Target.Debug
          | None -> false
        in
        let sanitize =
          match config with Some c -> sanitize_set c | None -> []
        in
        let ir =
          Va_codegen.emit_module ~source:(file, source) ~debug_info ~sanitize
            ~target merged
        in
        match Va_codegen.check_llvm_ir ir with
        | Error msg -> Error msg
        | Ok () -> Ok (ir, merged.Va_mir.Mir.mlink_libs))

let default_output () = if Sys.win32 then "a.exe" else "a.out"

let fail msg =
  if
    String.starts_with ~prefix:"error" msg || String.starts_with ~prefix:"{" msg
  then prerr_endline msg
  else prerr_endline ("error: " ^ msg);
  exit 1

(* Entry point: an explicit file argument wins; with none, the package
   default is used (va.toml `entry`, else src/main.va, else src/lib.va
   for check/test/bench). *)
let entry_path config ~command ~allow_lib =
  match config.Cli.source with
  | Some path -> path
  | None -> (
      match Driver_modules.resolve_entry ~allow_lib with
      | Some path -> path
      | None ->
          prerr_endline
            ("error: no entry point found for `va " ^ command
           ^ "`. Pass a file, for example `va " ^ command
           ^ " main.va`, or create src/main.va in your package (or set "
           ^ "`entry` in va.toml)");
          exit 2)

let dump_ir config =
  let target = target_of_config config in
  let file = entry_path config ~command:"dump" ~allow_lib:true in
  let source =
    match read_source file with Ok source -> source | Error msg -> fail msg
  in
  match load_hir ~config ~target ~visited:[] ~file source with
  | Error msg -> fail msg
  | Ok (_hir, mirs, _imports) ->
      let mir = Driver_merge.merge_mir mirs in
      if Sys.getenv_opt "VA_DUMP_LLVM" = Some "1" then
        print_string
          (Va_codegen.emit_module ~source:(file, source)
             ~debug_info:
               (config.Cli.debug_info || config.Cli.mode = Target.Debug)
             ~target mir)
      else print_endline (Va_mir.Mir_pp.module_to_string mir)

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
  let file = entry_path config ~command:"build" ~allow_lib:false in
  let source = read_source file in
  validate_sanitize config;
  match
    Result.bind source (fun source ->
        match Driver_modules.manifest_check ~target file with
        | Error msg -> Error msg
        | Ok native_libs ->
            Result.map
              (fun (ir, libs) -> (ir, libs @ native_libs))
              (compile_source ~config ~file ~target source))
  with
  | Error _ as err -> err
  | Ok (llvm_ir, link_libs) ->
      let output =
        match config.Cli.output with Some o -> o | None -> default_output ()
      in
      Llvm_toolchain.build
        ~libs:(config.Cli.libs @ link_libs)
        ~target ~llvm_ir ~output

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
  validate_sanitize config;
  let target = target_of_config config in
  let path = entry_path config ~command:"check" ~allow_lib:true in
  match read_source path with
  | Error msg -> fail msg
  | Ok source -> (
      match Driver_modules.manifest_check ~target path with
      | Error msg -> fail msg
      | Ok _ -> (
          match load_hir ~config ~target ~visited:[] ~file:path source with
          | Error msg -> fail msg
          | Ok _ -> ()))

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

(* Test/bench runner (D-TOO-3): each test/bench item is renamed to a
   function and run in its own process via a synthesized main, so a panic
   in one test does not hide the rest. *)
let test_items = Driver_cases_parse.test_items
let rename_tests = Driver_cases_parse.rename_tests

let run_cases config ~bench =
  validate_sanitize config;
  let target = target_of_config config in
  let path =
    entry_path config
      ~command:(if bench then "bench" else "test")
      ~allow_lib:true
  in
  match read_source path with
  | Error msg -> fail msg
  | Ok source ->
      let items =
        List.filter
          (fun (kind, name, tags) ->
            (kind = if bench then "bench" else "test")
            &&
            match config.Cli.filter with
            | None -> true
            | Some f ->
                let rec contains i =
                  i + String.length f <= String.length name
                  && (String.sub name i (String.length f) = f
                     || contains (i + 1))
                in
                contains 0 || List.mem f tags)
          (test_items source)
      in
      if items = [] then (
        Printf.printf "0 %s\n" (if bench then "benches" else "tests");
        exit 0);
      let renamed = rename_tests source in
      let all_items = test_items source in
      let failures = ref 0 in
      List.iter
        (fun (_, name, _) ->
          let idx =
            let rec find i = function
              | [] -> 0
              | (_, n, _) :: rest ->
                  if n = name then i + 1 else find (i + 1) rest
            in
            find 0 all_items
          in
          let main_src =
            if bench then
              Printf.sprintf
                "\n\
                 fn main(): i32 {\n\
                \    var i: i32 = 0\n\
                \    while i < 1000 {\n\
                \        __va_case_%d()\n\
                \        i = i + 1\n\
                \    }\n\
                \    0\n\
                 }\n"
                idx
            else
              Printf.sprintf "\nfn main(): i32 { __va_case_%d()\n    0\n}\n" idx
          in
          match
            compile_source ~config ~file:path ~target (renamed ^ main_src)
          with
          | Error msg ->
              incr failures;
              Printf.printf "FAIL %s (compile)\n%s\n" name msg
          | Ok (ir, link_libs) -> (
              let output = default_output () in
              match
                Llvm_toolchain.build ~libs:link_libs ~target ~llvm_ir:ir ~output
              with
              | Error msg ->
                  incr failures;
                  Printf.printf "FAIL %s (link) %s\n" name msg
              | Ok () ->
                  let started = Unix.gettimeofday () in
                  let code = run_program output in
                  let elapsed = Unix.gettimeofday () -. started in
                  if code = 0 then
                    if bench then
                      Printf.printf "bench %s: %.3f ms/iter (1000 iters)\n" name
                        (elapsed *. 1000.0 /. 1000.0)
                    else Printf.printf "ok %s\n" name
                  else (
                    incr failures;
                    Printf.printf "FAIL %s (exit %d)\n" name code)))
        items;
      Printf.printf "%d passed, %d failed\n"
        (List.length items - !failures)
        !failures;
      if !failures > 0 then exit 1

let fmt config = Driver_fmt_cmd.fmt ~target_of_config ~read_source ~fail config

(* Tooling (D-TOO-1/6/8/9): doc generation, lint, package scaffold,
   minimal LSP over stdio, and fix (formatter + machine-applicable
   lint fixes). *)
let lsp config =
  Driver_lsp.run ~target:(target_of_config config)
    ~format_source:Driver_format.format_source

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
          | Ok () ->
              exit
                (run_program
                   (match config.Cli.output with
                   | Some o -> o
                   | None -> default_output ())))
      | Cli.Dump_ir -> dump_ir config
      | Cli.Lex -> (
          match config.source with
          | None ->
              prerr_endline "error: va lex requires a SOURCE file";
              exit 2
          | Some path -> lex_source config path)
      | Cli.Check -> check config
      | Cli.Explain -> explain config
      | Cli.Test -> run_cases config ~bench:false
      | Cli.Bench -> run_cases config ~bench:true
      | Cli.Fmt -> fmt config
      | Cli.Doc -> Driver_tooling.doc config
      | Cli.Lint -> Driver_tooling.lint config
      | Cli.New -> Driver_tooling.new_package config
      | Cli.Lsp -> lsp config
      | Cli.Fix ->
          fmt config;
          Driver_tooling.lint config
      | Cli.Add -> (
          match (config.Cli.source, config.Cli.extra) with
          | Some name, Some path -> (
              match Driver_package_ops.add_dep (Sys.getcwd ()) name path with
              | Ok msg -> print_endline msg
              | Error msg -> fail msg)
          | _ ->
              prerr_endline "error: va add requires NAME and PATH";
              exit 2)
      | Cli.Remove -> (
          match config.Cli.source with
          | Some name -> (
              match Driver_package_ops.remove_dep (Sys.getcwd ()) name with
              | Ok msg -> print_endline msg
              | Error msg -> fail msg)
          | None ->
              prerr_endline "error: va remove requires NAME";
              exit 2)
      | Cli.Update -> (
          match Driver_package_ops.update (Sys.getcwd ()) with
          | Ok msg -> print_endline msg
          | Error msg -> fail msg)
      | Cli.Publish -> (
          match
            Driver_registry.publish ~cwd:(Sys.getcwd ())
              ~dry_run:config.Cli.dry_run ~registry:config.Cli.registry
          with
          | Ok msg -> print_endline msg
          | Error msg -> fail msg))
