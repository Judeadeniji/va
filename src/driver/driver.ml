open Va_base

let target_of_config (config : Cli.config) =
  let base =
    match config.target with Some target -> target | None -> Target.default
  in
  { base with mode = config.mode; freestanding = config.freestanding }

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
          match
            match
              Driver_modules.resolve_import_path ~from_file:file literal
            with
            | Some _ as p -> p
            | None ->
                Driver_modules.resolve_manifest_import ~from_file:file literal
          with
          | None ->
              if List.mem literal Driver_modules.stdlib_names then
                load_imports acc rest
              else
                Error
                  (Printf.sprintf
                     "error[E0202]: unknown import \"%s\" from %s: no such \
                      file, manifest dependency, or stdlib package"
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
                        ((literal, path, dep_hir, dep_mirs, dep_imports) :: acc)
                        rest)))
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
            ~imports:(List.map (fun (lit, _, hir) -> (lit, hir)) imports)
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
                  let canonical path =
                    try Unix.realpath path with Unix.Unix_error _ -> path
                  in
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
                  let dep_decls =
                    Driver_merge.dedup_by
                      (fun (item : Va_hir.Hir.item) ->
                        match item.Va_hir.Hir.idesc with
                        | Va_hir.Hir.Item_struct { sname; _ } -> sname
                        | Va_hir.Hir.Item_enum { ename; _ } -> ename
                        | Va_hir.Hir.Item_type_alias { tname; _ } -> tname
                        | _ -> "")
                      (List.concat_map
                         (fun (_, _, dep_hir, _, _) ->
                           List.filter
                             (fun (item : Va_hir.Hir.item) ->
                               match item.Va_hir.Hir.idesc with
                               | Va_hir.Hir.Item_struct _
                               | Va_hir.Hir.Item_enum _
                               | Va_hir.Hir.Item_type_alias _ ->
                                   true
                               | _ -> false)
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
      | "address" | "leak" | "undefined" -> ()
      | "thread" ->
          prerr_endline
            "error: --sanitize thread is not available: VA has no race \
             detector yet, so the flag would check nothing. Use --sanitize \
             address,leak for heap checks";
          exit 2
      | other ->
          prerr_endline
            ("error: unknown sanitizer `" ^ other
           ^ "`. Known sanitizers: address, leak, undefined (comma-separated, \
              for example --sanitize address,leak)");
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

let dump_ir config =
  let target = target_of_config config in
  let file = Option.value config.Cli.source ~default:"<input>" in
  let source =
    match config.Cli.source with
    | None -> "fn main(): i32 { 42 }"
    | Some path -> (
        match read_source path with
        | Ok source -> source
        | Error msg -> fail msg)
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
  let source =
    match config.Cli.source with
    | None -> Ok "fn main(): i32 { 42 }"
    | Some path -> read_source path
  in
  let file = match config.Cli.source with Some p -> p | None -> "<input>" in
  validate_sanitize config;
  match
    Result.bind source (fun source ->
        match Driver_modules.manifest_check file with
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
  match config.Cli.source with
  | None ->
      prerr_endline "error: va check requires a SOURCE file";
      exit 2
  | Some path -> (
      match read_source path with
      | Error msg -> fail msg
      | Ok source -> (
          match Driver_modules.manifest_check path with
          | Error msg -> fail msg
          | Ok _ -> (
              match load_hir ~config ~target ~visited:[] ~file:path source with
              | Error msg -> fail msg
              | Ok _ -> ())))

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
let trim_left s =
  let rec go i =
    if i < String.length s && (s.[i] = ' ' || s.[i] = '\t') then go (i + 1)
    else String.sub s i (String.length s - i)
  in
  go 0

let case_of_line line =
  let t = trim_left line in
  let parse kind =
    let prefix = kind ^ " \"" in
    if String.starts_with ~prefix t then
      match String.index_from_opt t (String.length prefix) '"' with
      | Some stop ->
          Some
            ( kind,
              String.sub t (String.length prefix) (stop - String.length prefix)
            )
      | None -> None
    else None
  in
  match parse "test" with Some _ as r -> r | None -> parse "bench"

let tag_of_line line =
  let t = trim_left line in
  let prefix = "#[tag(\"" in
  if String.starts_with ~prefix t then
    match String.index_from_opt t (String.length prefix) '"' with
    | Some stop ->
        Some (String.sub t (String.length prefix) (stop - String.length prefix))
    | None -> None
  else None

(* Each case carries the #[tag("...")] labels written directly above it;
   --filter matches the case name or any of its tags. *)
let test_items source =
  let pending = ref [] in
  String.split_on_char '\n' source
  |> List.filter_map (fun line ->
      match tag_of_line line with
      | Some tag ->
          pending := tag :: !pending;
          None
      | None -> (
          match case_of_line line with
          | Some (kind, name) ->
              let tags = List.rev !pending in
              pending := [];
              Some (kind, name, tags)
          | None ->
              if trim_left line <> "" then pending := [];
              None))

let rename_tests source =
  let counter = ref 0 in
  String.split_on_char '\n' source
  |> List.map (fun line ->
      match case_of_line line with
      | Some _ ->
          incr counter;
          Printf.sprintf "fn __va_case_%d(): void {" !counter
      | None when tag_of_line line <> None -> ""
      | None ->
          let t = trim_left line in
          if
            String.starts_with ~prefix:"fn main(" t
            || String.starts_with ~prefix:"fn main (" t
          then "fn __va_user_main" ^ String.sub t 7 (String.length t - 7)
          else line)
  |> String.concat "\n"

let run_cases config ~bench =
  validate_sanitize config;
  let target = target_of_config config in
  match config.Cli.source with
  | None ->
      prerr_endline "error: va test/bench requires a SOURCE file";
      exit 2
  | Some path -> (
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
                  Printf.sprintf "\nfn main(): i32 { __va_case_%d()\n    0\n}\n"
                    idx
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
                    Llvm_toolchain.build ~libs:link_libs ~target ~llvm_ir:ir
                      ~output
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
                          Printf.printf "bench %s: %.3f ms/iter (1000 iters)\n"
                            name
                            (elapsed *. 1000.0 /. 1000.0)
                        else Printf.printf "ok %s\n" name
                      else (
                        incr failures;
                        Printf.printf "FAIL %s (exit %d)\n" name code)))
            items;
          Printf.printf "%d passed, %d failed\n"
            (List.length items - !failures)
            !failures;
          if !failures > 0 then exit 1)

(* Formatter v1: normalize indentation by brace depth, trim trailing
   whitespace, single final newline. Lines inside fenced strings are
   left untouched. *)
(* Formatter (D-TOO-1): parse-validated, trivia-aware line formatter.
   Brace depth and spacing normalization consider only code segments:
   braces/spaces inside strings, char literals, and comments are never
   touched, and fenced-string content lines are preserved verbatim. *)
let fmt config =
  let format_one path source =
    let target = target_of_config config in
    match Va_syntax.Parser.parse_file_recover target source with
    | _, (_ :: _ as diags) ->
        fail (Driver_diag.format_diagnostics ~config ~file:path ~source diags)
    | _, [] -> Driver_format.format_source source
  in
  match config.Cli.source with
  | None ->
      prerr_endline
        "error: va fmt needs a file, a directory, or `-` to read from stdin";
      exit 2
  | Some "-" ->
      let source = In_channel.input_all In_channel.stdin in
      let formatted = format_one "<stdin>" source in
      if config.Cli.check_only then (
        if formatted <> source then (
          prerr_endline "stdin is not formatted";
          exit 1))
      else print_string formatted
  | Some path when Sys.is_directory path ->
      let rec collect dir =
        Sys.readdir dir |> Array.to_list |> List.sort String.compare
        |> List.concat_map (fun name ->
            let child = Filename.concat dir name in
            if Sys.is_directory child then collect child
            else if Filename.check_suffix child ".va" then [ child ]
            else [])
      in
      let unformatted = ref [] in
      List.iter
        (fun file ->
          match read_source file with
          | Error msg -> fail msg
          | Ok source ->
              let formatted = format_one file source in
              if config.Cli.check_only then (
                if formatted <> source then unformatted := file :: !unformatted)
              else if formatted <> source then
                Out_channel.with_open_bin file (fun oc ->
                    Out_channel.output_string oc formatted))
        (collect path);
      if !unformatted <> [] then (
        List.iter
          (fun file -> prerr_endline (file ^ " is not formatted"))
          (List.rev !unformatted);
        exit 1)
  | Some path -> (
      match read_source path with
      | Error msg -> fail msg
      | Ok source ->
          let formatted = format_one path source in
          if config.Cli.check_only then (
            if formatted <> source then (
              prerr_endline (path ^ " is not formatted");
              exit 1))
          else
            Out_channel.with_open_bin path (fun oc ->
                Out_channel.output_string oc formatted))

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
              match Driver_package.add_dep (Sys.getcwd ()) name path with
              | Ok msg -> print_endline msg
              | Error msg -> fail msg)
          | _ ->
              prerr_endline "error: va add requires NAME and PATH";
              exit 2)
      | Cli.Remove -> (
          match config.Cli.source with
          | Some name -> (
              match Driver_package.remove_dep (Sys.getcwd ()) name with
              | Ok msg -> print_endline msg
              | Error msg -> fail msg)
          | None ->
              prerr_endline "error: va remove requires NAME";
              exit 2)
      | Cli.Update -> (
          match Driver_package.update (Sys.getcwd ()) with
          | Ok msg -> print_endline msg
          | Error msg -> fail msg))
