open Va_base

let target_of_config = Driver_target.target_of_config
let target_of_config_lenient = Driver_target.target_of_config_lenient

let canonical_path path =
  match Driver_modules.stdlib_entry_identity_of_path path with
  | Some identity -> identity
  | None -> ( try Unix.realpath path with Unix.Unix_error _ -> path)

let read_source path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error msg -> Error msg

(* Summary counts come from the diagnostics themselves, never from
   counting [warning[] substrings in rendered text: colored output
   puts ANSI codes inside the headline, so text counting reported
   zero warnings on a terminal. Each warning-sink entry carries
   its (errors, warnings) counts beside the rendered text. The
   dedupe key matches [Driver_diag.format_diagnostics], so counts
   match what was printed. *)
let count_severities (diags : Diagnostic.t list) =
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
  List.fold_left
    (fun (errors, warnings) (d : Diagnostic.t) ->
      match d.severity with
      | Diagnostic.Error -> (errors + 1, warnings)
      | Diagnostic.Warning -> (errors, warnings + 1)
      | Diagnostic.Note | Diagnostic.Help -> (errors, warnings))
    (0, 0) diags

let sink_add sink text diags =
  if not (List.exists (fun (seen, _, _) -> seen = text) !sink) then
    let errors, warnings = count_severities diags in
    sink := !sink @ [ (text, errors, warnings) ]

(* Phase timings for [va build -v], [va check -v], and
   [VA_CHECK_PROFILE], accumulated across every module loaded,
   imports included, with the stdlib share split out. Load is
   reading, group expansion, and import discovery; parse and
   typecheck are the two halves of HIR lowering; MIR is both MIR
   lowerings, whose flow, escape, and must-consume diagnostics are
   part of what [va check] reports, so check cannot skip them. *)
let timed profile phase ~stdlib f =
  match profile with
  | None -> f ()
  | Some profile ->
      let started = Unix.gettimeofday () in
      let result = f () in
      Driver_timing.record profile phase ~stdlib
        (Unix.gettimeofday () -. started);
      result

(* A module reached again through another import path (diamond
   imports: hello -> fmt -> mem and hello -> io -> mem) is checked
   once per compilation and shared. HIR and MIR values are immutable
   and every consumer renames by copying, so sharing is safe; cycle
   detection still runs first, and only successful loads are cached.
   Warnings from a shared module are reported once, not once per
   import path. *)
let demand_covers have want =
  match (have, want) with
  | Driver_reach.All, _ -> true
  | _, Driver_reach.All -> false
  | Driver_reach.Names have, Driver_reach.Names want ->
      List.for_all (fun name -> List.mem name have) want

let demand_union a b =
  match (a, b) with
  | Driver_reach.All, _ | _, Driver_reach.All -> Driver_reach.All
  | Driver_reach.Names a, Driver_reach.Names b ->
      Driver_reach.Names (List.sort_uniq compare (a @ b))

let rec load_hir ?config ?source_cache ?warning_sink ?diag_sink ?linted_sink
    ?group ?profile ?load_cache ?(roots = Driver_reach.Check)
    ?(demand = Driver_reach.All) ?root_package ?(check_deps = false)
    ?(extra = []) ~(target : Target.t) ~visited ~file source =
  (* Identity is canonical: the entry file spelled relative and the
     same file reached through an import spelled absolute are one
     module, so a cycle is caught at the import that closes it. *)
  if List.exists (fun seen -> canonical_path seen = canonical_path file) visited
  then
    Error
      (Printf.sprintf
         "error[E0203]: these files import each other in a circle involving \
          %s. Break the circle by moving the shared code into a third file"
         file)
  else
    let root_package =
      match root_package with
      | Some package -> package
      | None -> Driver_modules.package_identity file
    in
    let own = Driver_modules.package_identity file = root_package in
    let demand =
      if check_deps || (own && roots = Driver_reach.Check) then Driver_reach.All
      else demand
    in
    let demand =
      match load_cache with
      | Some cache -> (
          match Hashtbl.find_opt cache (canonical_path file) with
          | Some (cached_demand, _) -> demand_union cached_demand demand
          | None -> demand)
      | None -> demand
    in
    match
      match load_cache with
      | Some cache -> (
          match Hashtbl.find_opt cache (canonical_path file) with
          | Some (cached_demand, result) when demand_covers cached_demand demand
            ->
              Some result
          | _ -> None)
      | None -> None
    with
    | Some result -> result
    | None -> (
        let stdlib = Driver_modules.stdlib_identity_of_path file <> None in
        (match profile with
        | Some p -> Driver_timing.record_module p ~stdlib
        | None -> ());
        match
          timed profile Driver_timing.Load ~stdlib (fun () ->
              match group with
              | Some group ->
                  Driver_group.expand_module_group ?config ~read_source
                    ?source_cache ?warning_sink ~target ~file ~group source
              | None -> (
                  match Driver_group.group_for_path ~target file with
                  | Error msg -> Error msg
                  | Ok None -> Ok (source, [])
                  | Ok (Some group) ->
                      Driver_group.expand_module_group ?config ~read_source
                        ?source_cache ?warning_sink ~target ~file ~group source))
        with
        | Error _ as e -> e
        | Ok (source, segments) -> (
            let literals =
              timed profile Driver_timing.Load ~stdlib (fun () ->
                  Driver_modules.imports_with_spans_of_source target source)
            in
            (* Import errors anchor on the quoted path string. *)
            let import_error span msg =
              Error
                (Driver_diag.format_import_error ?config ~file ~source ~segments
                   ~span msg)
            in
            (* [alias] shorthand resolves by the expanded form, but
               the written form stays the import's key, and the
               target keeps its own identity either way. The
               expansion flag carries the manifest's sanction to
               cross a package boundary, which a written relative
               import does not have. *)
            let parsed =
              timed profile Driver_timing.Parse ~stdlib (fun () ->
                  Va_syntax.Parser.parse_file_recover target source)
            in
            let reach_plan =
              match parsed with
              | file_ast, [] ->
                  Some (Driver_reach.plan ~roots ~own ~demand ~extra file_ast)
              | _ -> None
            in
            (match (profile, reach_plan) with
            | Some profile, Some plan ->
                Driver_timing.record_bodies profile
                  ~kept:plan.Driver_reach.kept_bodies
                  ~total:plan.Driver_reach.total_bodies
            | _ -> ());
            (* Lint is independently usable: syntax, correctness, and
               guideline findings for every own-package file in the
               graph are reported even when imports, parsing,
               typechecking, or MIR lowering fail, because most
               families need only syntax and scope. Dependency and
               stdlib files are not linted here; they answer to their
               own package's check.
               Mandatory diagnostics keep precedence: a lint finding
               with the same code and span as an external diagnostic
               is dropped, never duplicated. On a failure path,
               fixes carried by external (type-dependent) diagnostics
               are stripped, and on parse-broken source every fix is
               stripped, so [va check --fix] only applies fixes that
               do not depend on broken types or a recovered AST; the
               stripped findings stay in the report and are named as
               unfixable by the fix pass. *)
            let report_lint ~strip_external_fixes ~strip_all_fixes
                external_diags =
              let cli_warn =
                match config with Some c -> c.Cli.warn | None -> []
              in
              (* The root package's manifest sets levels for its own
                   files; a dependency answers to CLI flags only here,
                   since its own manifest was already honored when it
                   was the root of its own build. *)
              let levels, manifest_error =
                if not own then (Driver_lint_config.cli_only cli_warn, [])
                else
                  match Driver_lint_config.for_file_with_cli file cli_warn with
                  | Ok levels -> (levels, [])
                  | Error msg ->
                      let msg =
                        if String.starts_with ~prefix:"error[E0202]: " msg then
                          String.sub msg 15 (String.length msg - 15)
                        else msg
                      in
                      ( Driver_lint_config.cli_only cli_warn,
                        [ Va_base.Diagnostic.error ~code:"E0202" msg ] )
              in
              let lint, kept_external =
                if own then
                  Driver_lint.lint_source_with levels target source
                    external_diags
                else ([], external_diags)
              in
              let strip_fix (d : Diagnostic.t) = { d with fix = None } in
              let kept_external =
                if strip_external_fixes || strip_all_fixes then
                  List.map strip_fix kept_external
                else kept_external
              in
              let lint =
                if strip_all_fixes then List.map strip_fix lint else lint
              in
              let all_warnings = kept_external @ manifest_error @ lint in
              let seen = ref [] in
              let all_warnings =
                List.filter
                  (fun (d : Diagnostic.t) ->
                    let key =
                      (d.code, d.span.Span.start_off, d.span.Span.end_off)
                    in
                    if List.mem key !seen then false
                    else (
                      seen := key :: !seen;
                      true))
                  all_warnings
              in
              let kept, promoted =
                Driver_diag.apply_warning_policy ~levels config all_warnings
              in
              (* Plain [va check] reports mandatory errors and
                   enforced lint families; guideline warnings belong
                   to [va check --lint] (or an explicit -W<family> /
                   -Werror). Other commands keep reporting compiler
                   warnings as before. *)
              let kept =
                match config with
                | Some c
                  when c.Cli.command = Cli.Check && (not c.Cli.lint)
                       && (not c.Cli.lint_fix)
                       && not (List.mem "error" c.Cli.warn) ->
                    List.filter
                      (fun (d : Diagnostic.t) ->
                        d.severity = Diagnostic.Error
                        ||
                        match Lint_family.of_code d.code with
                        | None -> true
                        | Some family ->
                            List.exists
                              (fun w ->
                                w = family.Lint_family.fname
                                || w = Lint_family.group_name)
                              c.Cli.warn)
                      kept
                | _ -> kept
              in
              (match diag_sink with
              | Some sink when own ->
                  sink := !sink @ List.map (fun d -> (file, d)) kept
              | _ -> ());
              (match linted_sink with
              | Some sink when own -> sink := file :: !sink
              | _ -> ());
              let promoted =
                promoted
                || List.exists
                     (fun d ->
                       d.Va_base.Diagnostic.severity = Va_base.Diagnostic.Error)
                     kept
              in
              let quiet =
                match config with Some c -> c.Cli.quiet | None -> false
              in
              (if kept <> [] && not quiet then
                 let text =
                   Driver_diag.format_diagnostics ?config ~file ~source
                     ~segments kept
                 in
                 match warning_sink with
                 | Some sink -> sink_add sink text kept
                 | None -> prerr_endline text);
              (kept, promoted)
            in
            (* On a failure path only [va check] gains the lint
               report; build, run, and test keep their old error
               surface. *)
            let report_lint_on_failure ~parse_broken external_diags =
              match config with
              | Some c when c.Cli.command = Cli.Check ->
                  ignore
                    (report_lint ~strip_external_fixes:true
                       ~strip_all_fixes:parse_broken external_diags)
              | _ -> ()
            in
            (* A failed pass still reports lint: lint-family
               diagnostics the pass produced join the syntax lint
               report, mandatory diagnostics stay the error. *)
            let failure_with_lint ~parse_broken diags =
              let mandatory, external_lint =
                List.partition
                  (fun (d : Diagnostic.t) -> Lint_family.of_code d.code = None)
                  diags
              in
              report_lint_on_failure ~parse_broken external_lint;
              match mandatory with
              | [] ->
                  Error
                    "error: lint diagnostics at deny or forbid level, or \
                     warnings promoted by -Werror"
              | _ ->
                  Error
                    (Driver_diag.format_diagnostics ?config ~file ~source
                       ~segments mandatory)
            in
            let demand_for literal =
              match reach_plan with
              | None -> Driver_reach.All
              | Some plan ->
                  List.fold_left
                    (fun acc (lit, d) ->
                      if lit = literal then demand_union acc d else acc)
                    (Driver_reach.Names []) plan.Driver_reach.import_demands
            in
            let rec load_imports acc = function
              | [] -> Ok (List.rev acc)
              | (orig, written, span) :: rest -> (
                  match Driver_modules.expand_alias ~from_file:file written with
                  | Error msg -> import_error span msg
                  | Ok ("builtin", _) ->
                      (* Compiler-generated per compilation; there is
                         no stdlib/builtin module to load or emit. *)
                      load_imports acc rest
                  | Ok (literal, alias_sanctioned) -> (
                      match
                        Driver_modules.import_error ~target ~alias_sanctioned
                          ~from_file:file literal
                      with
                      | Some msg -> import_error span msg
                      | None -> (
                          match
                            match
                              Driver_group.resolve_module_group ~target
                                ~alias_sanctioned ~from_file:file literal
                            with
                            | Error msg -> Error msg
                            | Ok (Some group) ->
                                Ok (Some (group.primary, Some group))
                            | Ok None -> (
                                match
                                  match
                                    Driver_modules.resolve_manifest_import
                                      ~target ~from_file:file literal
                                  with
                                  | Some _ as p -> p
                                  | None ->
                                      Driver_modules.stdlib_package_path literal
                                with
                                | Some path -> Ok (Some (path, None))
                                | None -> Ok None)
                          with
                          | Error msg -> import_error span msg
                          | Ok None ->
                              if List.mem literal Driver_modules.stdlib_names
                              then load_imports acc rest
                              else
                                import_error span
                                  (match
                                     Driver_modules.import_error ~target
                                       ~alias_sanctioned ~from_file:file literal
                                   with
                                  | Some msg -> msg
                                  | None ->
                                      Printf.sprintf
                                        "error[E0202]: unknown import \"%s\"%s \
                                         from %s: no such file, manifest \
                                         dependency, [alias] target, or stdlib \
                                         package. Check the path, or declare \
                                         it in va.toml"
                                        written
                                        (if literal = written then ""
                                         else
                                           Printf.sprintf " (alias for \"%s\")"
                                             literal)
                                        file)
                          | Ok (Some (path, dep_group)) -> (
                              let dep_own =
                                Driver_modules.package_identity path
                                = root_package
                              in
                              let dep_demand =
                                if check_deps then Driver_reach.All
                                else demand_for literal
                              in
                              if
                                (not dep_own)
                                && dep_demand = Driver_reach.Names []
                              then
                                (* Unused dependency import: existence
                                   and boundary checks above already
                                   ran; the package is not loaded. An
                                   import cycle is still a cycle even
                                   when the closing import is unused. *)
                                if
                                  List.exists
                                    (fun seen ->
                                      canonical_path seen = canonical_path path)
                                    (file :: visited)
                                then
                                  import_error span
                                    (Printf.sprintf
                                       "error[E0203]: these files import each \
                                        other in a circle involving %s. Break \
                                        the circle by moving the shared code \
                                        into a third file"
                                       path)
                                else load_imports acc rest
                              else
                                match
                                  match source_cache with
                                  | Some cache -> (
                                      match Hashtbl.find_opt cache path with
                                      | Some text -> Ok text
                                      | None -> (
                                          match read_source path with
                                          | Ok text ->
                                              Hashtbl.replace cache path text;
                                              Ok text
                                          | Error _ as e -> e))
                                  | None -> read_source path
                                with
                                | Error msg -> Error msg
                                | Ok dep_source -> (
                                    match
                                      load_hir ?config ?source_cache
                                        ?warning_sink ?diag_sink ?linted_sink
                                        ?group:dep_group ?profile ?load_cache
                                        ~roots ~demand:dep_demand ~root_package
                                        ~check_deps
                                        ~extra:
                                          (match dep_demand with
                                          | Driver_reach.Names names -> names
                                          | Driver_reach.All -> extra)
                                        ~target ~visited:(file :: visited)
                                        ~file:path dep_source
                                    with
                                    | Error msg -> import_error span msg
                                    | Ok (dep_hir, dep_mirs, dep_imports) ->
                                        load_imports
                                          (( orig,
                                             path,
                                             dep_hir,
                                             dep_mirs,
                                             dep_imports )
                                          :: acc)
                                          rest)))))
            in
            match
              load_imports []
                (List.map (fun (l, span) -> (l, l, span)) literals)
            with
            | Error _ as e ->
                report_lint_on_failure ~parse_broken:(snd parsed <> []) [];
                e
            | Ok deps -> (
                (* A module loaded again under a wider demand replaces
                   its cache entry; snapshots embedded by earlier
                   importers must not shadow the wider exports. *)
                let refresh path hir =
                  match load_cache with
                  | Some cache -> (
                      match Hashtbl.find_opt cache (canonical_path path) with
                      | Some (_, Ok (fresh, _, _)) -> fresh
                      | _ -> hir)
                  | None -> hir
                in
                let deps =
                  List.map
                    (fun (lit, path, hir, mirs, transitive) ->
                      (lit, path, refresh path hir, mirs, transitive))
                    deps
                in
                (* Direct imports first: the module table is keyed by
                   import literal, and a relative literal such as
                   [./internal] names different files in different
                   packages (mem/src/heap/internal.va versus
                   thread/src/internal.va). A transitive entry must
                   never shadow this file's own direct import of the
                   same literal. *)
                let imports =
                  List.map (fun (lit, path, hir, _, _) -> (lit, path, hir)) deps
                  @ List.concat_map
                      (fun (_, _, _, _, transitive) ->
                        List.map
                          (fun (lit, path, hir) ->
                            (lit, path, refresh path hir))
                          transitive)
                      deps
                in
                match
                  timed profile Driver_timing.Typecheck ~stdlib (fun () ->
                      match parsed with
                      | _, (_ :: _ as diags) -> Error diags
                      | file_ast, [] ->
                          let file_ast =
                            match reach_plan with
                            | Some plan -> plan.Driver_reach.file
                            | None -> file_ast
                          in
                          Va_hir.lower_parsed_with_imports ~target
                            ~name:(canonical_path file)
                            ~imports:
                              (List.map
                                 (fun (lit, path, hir) ->
                                   ( lit,
                                     canonical_path path,
                                     Driver_modules.package_identity file
                                     = Driver_modules.package_identity path,
                                     hir ))
                                 imports)
                            file_ast)
                with
                | Error diags ->
                    failure_with_lint ~parse_broken:(snd parsed <> []) diags
                | Ok hir -> (
                    let canonical = canonical_path in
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
                                   | Va_hir.Hir.Member_binding _
                                   | Va_hir.Hir.Member_template _
                                   | Va_hir.Hir.Member_reexport _ ->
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
                    match
                      timed profile Driver_timing.Mir ~stdlib (fun () ->
                          Va_mir.lower_module_with_warnings ~target hir)
                    with
                    | Error diags -> failure_with_lint ~parse_broken:false diags
                    | Ok (mir, warnings) ->
                        let _kept, promoted =
                          report_lint ~strip_external_fixes:false
                            ~strip_all_fixes:false
                            (hir.Va_hir.Hir.mwarnings @ warnings)
                        in
                        if promoted then
                          Error
                            "error: lint diagnostics at deny or forbid level, \
                             or warnings promoted by -Werror"
                        else
                          let canonical = canonical_path in
                          let dep_mirs =
                            List.concat_map
                              (fun (_, path, _, mirs, _) ->
                                List.map
                                  (Driver_merge.rename_mir_module
                                     (canonical path))
                                  mirs)
                              deps
                          in
                          let rewrite_refs (m : Va_mir.Mir.module_) =
                            let module Mir = Va_mir.Mir in
                            let map_path = function
                              | lit :: rest -> (
                                  (* Associated constructors carry an
                                     internal marker on the module
                                     segment; resolve through it. *)
                                  let bare =
                                    if
                                      String.length lit > 1
                                      && (lit.[0] = '\x00' || lit.[0] = '_')
                                    then String.sub lit 1 (String.length lit - 1)
                                    else lit
                                  in
                                  match
                                    List.find_opt
                                      (fun (l, _, _) -> l = lit || l = bare)
                                      imports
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
                                                          Mir.Fn_ref
                                                            (map_path path)
                                                      | Mir.Fn_value path ->
                                                          Mir.Fn_value
                                                            (map_path path)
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
                          let result =
                            Ok (hir, dep_mirs @ [ rewrite_refs mir ], imports)
                          in
                          (match load_cache with
                          | Some cache ->
                              let stored_demand =
                                match
                                  Hashtbl.find_opt cache (canonical_path file)
                                with
                                | Some (previous, _) ->
                                    demand_union previous demand
                                | None -> demand
                              in
                              Hashtbl.replace cache (canonical_path file)
                                (stored_demand, result)
                          | None -> ());
                          result))))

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

let compile_source ?config ?profile ?(roots = Driver_reach.Build)
    ?(file = "<input>") ~(target : Target.t) source =
  match
    load_hir ?config ?profile ~load_cache:(Hashtbl.create 64) ~roots
      ~demand:
        (match roots with
        | Driver_reach.Build -> Driver_reach.Names []
        | Driver_reach.Check -> Driver_reach.All)
      ~check_deps:
        (match config with Some c -> c.Cli.check_deps | None -> false)
      ~target ~visited:[] ~file source
  with
  | Error _ as e -> e
  | Ok (hir, mirs, _imports) ->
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
        timed profile Driver_timing.Codegen ~stdlib:false (fun () ->
            let merged = Driver_prune.prune_mir (Driver_merge.merge_mir mirs) in
            let debug_info =
              match config with
              | Some c -> c.Cli.debug_info || c.Cli.optimize = Target.Debug
              | None -> false
            in
            let sanitize =
              match config with Some c -> sanitize_set c | None -> []
            in
            let ir =
              Driver_prune.prune_ir
                (Va_codegen.emit_module ~source:(file, source) ~debug_info
                   ~sanitize ~target merged)
            in
            match Va_codegen.check_llvm_ir ir with
            | Error msg -> Error msg
            | Ok () -> Ok (ir, merged.Va_mir.Mir.mlink_libs))

(* Default executable name: entry filename stem plus the target OS
   extension (prog.va -> prog, prog.exe on Windows, prog.wasm for
   wasm). A package build (no file argument) uses the package name.
   Never a.out. *)
let exe_extension (target : Target.t) =
  match target.Target.arch with
  | Target.Wasm32 -> ".wasm"
  | Target.X86_64 | Target.Aarch64 | Target.Riscv64 | Target.X86 | Target.Arm
    -> (
      match target.Target.os with
      | Target.Windows -> ".exe"
      | Target.Linux | Target.Macos | Target.Freebsd | Target.Wasi
      | Target.Freestanding ->
          "")

let default_output ~target ~file ~package_build =
  let stem =
    match (package_build, Driver_modules.package_name ()) with
    | true, Some name -> name
    | _ ->
        let base = Filename.basename file in
        if Filename.check_suffix base ".va" then Filename.chop_suffix base ".va"
        else Filename.remove_extension base
  in
  stem ^ exe_extension target

let fail config msg = Driver_style.fail_with config.Cli.color msg

(* Entry point: an explicit file argument wins; with none, the package
   default is used (va.toml `entry`/`bin`, else main.va beside
   va.toml, else lib.va beside va.toml for check/test/bench/dump). *)
let entry_path config ~command ~allow_lib =
  match config.Cli.source with
  | Some path when not (Sys.file_exists path) ->
      prerr_endline (Driver_select.missing_message path);
      exit 2
  | Some path when Sys.is_directory path -> (
      (* A directory selects its package entry, the same selection
         rule [va fmt] and [va check] use. *)
      match Driver_select.package_entry path with
      | Some entry -> entry
      | None -> (
          match
            List.find_opt
              (fun name ->
                let candidate = Filename.concat path name in
                Sys.file_exists candidate && not (Sys.is_directory candidate))
              ([ "main.va" ] @ if allow_lib then [ "lib.va" ] else [])
          with
          | Some name -> Filename.concat path name
          | None ->
              prerr_endline
                ("error: no entry point found in " ^ path ^ " for `va "
               ^ command
               ^ "`. Pass a .va file, or a package directory with \
                  va.toml                   and an entry");
              exit 2))
  | Some path when Filename.basename path = "va.toml" -> (
      match Driver_select.package_entry (Filename.dirname path) with
      | Some entry -> entry
      | None ->
          prerr_endline
            ("error: no entry point found for `va " ^ command ^ "` in "
           ^ Filename.dirname path
           ^ ". Set `entry` in va.toml, or pass a .va file");
          exit 2)
  | Some path -> path
  | None -> (
      match Driver_modules.resolve_entry ~allow_lib with
      | Some path -> path
      | None ->
          prerr_endline
            ("error: no entry point found for `va " ^ command
           ^ "`. Pass a file, for example `va " ^ command
           ^ " main.va`, or create main.va beside va.toml in your package (or \
              set " ^ "`entry` in va.toml)");
          exit 2)

let dump config =
  let target = target_of_config config in
  if config.Cli.dump_builtin then
    (* Facts only: no entry file is needed, and an entry argument, if
       given, does not change the facts for the selected target. *)
    match config.Cli.output with
    | None -> print_string (Va_base.Target.builtin_facts target)
    | Some output -> (
        try
          Out_channel.with_open_bin output (fun oc ->
              Out_channel.output_string oc (Va_base.Target.builtin_facts target))
        with Sys_error msg -> fail config msg)
  else
    let file = entry_path config ~command:"dump" ~allow_lib:true in
    let source =
      match read_source file with
      | Ok source -> source
      | Error msg -> fail config msg
    in
    match config.Cli.output with
    | Some output
      when (if Filename.is_relative output then
              Filename.concat (Sys.getcwd ()) output
            else output)
           =
           if Filename.is_relative file then
             Filename.concat (Sys.getcwd ()) file
           else file ->
        fail config
          ("output `" ^ output ^ "` would overwrite the source file `" ^ file
         ^ "`. Choose a different -o name")
    | _ -> (
        match
          load_hir ~config ~load_cache:(Hashtbl.create 64)
            ~roots:Driver_reach.Build ~demand:(Driver_reach.Names [])
            ~check_deps:config.Cli.check_deps ~target ~visited:[] ~file source
        with
        | Error msg -> fail config msg
        | Ok (_hir, mirs, _imports) ->
            let mir = Driver_merge.merge_mir mirs in
            (* Heading goes to stderr and only when color is enabled (a tty
             or --color=always), so stdout stays plain for piping. *)
            let heading label =
              let on = Driver_style.enabled config.Cli.color Unix.stderr in
              if on && not config.Cli.quiet then
                prerr_endline (Driver_style.accent on label ^ " " ^ file)
            in
            let deliver label contents =
              heading label;
              match config.Cli.output with
              | None -> print_string contents
              | Some output -> (
                  try
                    Out_channel.with_open_bin output (fun oc ->
                        Out_channel.output_string oc contents)
                  with Sys_error msg -> fail config msg)
            in
            if not (config.Cli.dump_llvm || config.Cli.dump_asm) then
              deliver "MIR for" (Va_mir.Mir_pp.module_to_string mir ^ "\n")
            else
              let has_main =
                List.exists
                  (fun (fn : Va_mir.Mir.fn) -> fn.Va_mir.Mir.fname = "main")
                  mir.Va_mir.Mir.mfns
              in
              let mir = if has_main then Driver_prune.prune_mir mir else mir in
              let ir =
                Va_codegen.emit_module ~source:(file, source)
                  ~debug_info:
                    (config.Cli.debug_info || config.Cli.optimize = Target.Debug)
                  ~sanitize:(sanitize_set config) ~target mir
              in
              let ir = if has_main then Driver_prune.prune_ir ir else ir in
              (match Va_codegen.check_llvm_ir ir with
              | Error msg -> fail config msg
              | Ok () -> ());
              if config.Cli.dump_asm then
                match config.Cli.output with
                | Some output -> (
                    heading "Assembly for";
                    match
                      Llvm_toolchain.emit_asm ~target ~llvm_ir:ir ~output
                    with
                    | Error msg -> fail config msg
                    | Ok () -> ())
                | None ->
                    let output = Filename.temp_file "va-dump" ".s" in
                    Fun.protect
                      ~finally:(fun () ->
                        try Sys.remove output with Sys_error _ -> ())
                      (fun () ->
                        match
                          Llvm_toolchain.emit_asm ~target ~llvm_ir:ir ~output
                        with
                        | Error msg -> fail config msg
                        | Ok () -> (
                            match read_source output with
                            | Error msg -> fail config msg
                            | Ok asm -> deliver "Assembly for" asm))
              else
                deliver "LLVM IR for"
                  (if String.ends_with ~suffix:"\n" ir then ir else ir ^ "\n"))

let lex_source config path =
  match read_source path with
  | Error _ ->
      prerr_endline (Driver_select.missing_message path);
      exit 2
  | Ok source -> (
      let out =
        Va_syntax.Lexer.tokenize_recover (target_of_config config) source
      in
      List.iter
        (fun (tok : Va_syntax.Token.t) ->
          print_endline (Va_syntax.Token.show tok))
        out.tokens;
      match out.diagnostics with
      | [] -> 0
      | diags ->
          prerr_endline
            (Driver_diag.format_diagnostics ~config ~file:path ~source diags);
          1)

let output_path config ~target ~file =
  match config.Cli.output with
  | Some o -> o
  | None ->
      default_output ~target ~file ~package_build:(config.Cli.source = None)

let build (config : Cli.config) =
  let started = Unix.gettimeofday () in
  let target = target_of_config config in
  let file = entry_path config ~command:"build" ~allow_lib:false in
  let output = output_path config ~target ~file in
  let absolute path =
    if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path
    else path
  in
  if absolute output = absolute file then
    Error
      ("error: output `" ^ output ^ "` would overwrite the source file `" ^ file
     ^ "`. Pass `-o <name>` to choose a different output name")
  else
    let on = Driver_style.enabled config.Cli.color Unix.stderr in
    if config.Cli.verbose then
      prerr_endline
        (Driver_style.accent on "Compiling"
        ^ " " ^ file ^ " (" ^ Va_base.Target.show target ^ ", "
        ^ Va_base.Target.optimize_to_string config.Cli.optimize
        ^ ")");
    let profile =
      if config.Cli.verbose then Some (Driver_timing.create ()) else None
    in
    let source = read_source file in
    validate_sanitize config;
    match
      Result.bind source (fun source ->
          match
            timed profile Driver_timing.Manifest ~stdlib:false (fun () ->
                Driver_modules.manifest_check ~config ~target file)
          with
          | Error msg -> Error msg
          | Ok native_libs ->
              Result.map
                (fun (ir, libs) -> (ir, libs @ native_libs))
                (compile_source ~config ?profile ~file ~target source))
    with
    | Error _ as err -> err
    | Ok (llvm_ir, link_libs) -> (
        match
          Llvm_toolchain.build
            ~libs:(config.Cli.libs @ link_libs)
            ~on_phase:
              (Option.map
                 (fun profile phase seconds ->
                   Driver_timing.record profile phase ~stdlib:false seconds)
                 profile)
            ~target ~llvm_ir ~output
        with
        | Ok () ->
            if config.Cli.verbose then (
              (match profile with
              | Some profile ->
                  prerr_endline
                    (Driver_timing.format profile
                       ~total:(Unix.gettimeofday () -. started))
              | None -> ());
              prerr_endline
                (Driver_style.success on "Finished"
                ^ " " ^ output
                ^ Printf.sprintf " in %.2fs" (Unix.gettimeofday () -. started)));
            Ok ()
        | Error _ as err -> err)

(* An explicit --color choice reaches the program too, so its panic
   output matches the driver's: always forces color on, never forces
   it off, auto leaves the environment (and tty detection) alone. *)
let run_program ?(args = []) ?(color = `Auto) path =
  let absolute =
    if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path
    else path
  in
  let env =
    let base =
      Array.to_list (Unix.environment ())
      |> List.filter (fun entry ->
          not
            (String.starts_with ~prefix:"NO_COLOR=" entry
            || String.starts_with ~prefix:"CLICOLOR_FORCE=" entry
            || String.starts_with ~prefix:"CLICOLOR=" entry))
    in
    match color with
    | `Always -> Array.of_list ("CLICOLOR_FORCE=1" :: base)
    | `Never -> Array.of_list ("NO_COLOR=1" :: base)
    | `Auto -> Unix.environment ()
  in
  try
    let pid =
      Unix.create_process_env absolute
        (Array.of_list (absolute :: args))
        env Unix.stdin Unix.stdout Unix.stderr
    in
    match snd (Unix.waitpid [] pid) with
    | Unix.WEXITED code -> code
    | Unix.WSIGNALED signal -> 128 + signal
    | Unix.WSTOPPED signal -> 128 + signal
  with Unix.Unix_error (err, _, _) ->
    prerr_endline
      ("error: failed to run " ^ path ^ ": " ^ Unix.error_message err);
    1

(* [va check] typechecks every declared target sequentially at the
   current optimize value; [--target] narrows to one and says so.
   Sources are read once and shared across targets. Identical
   diagnostics on several targets are reported once with the target
   list attached. No codegen, no linking, no mode multiplication. *)
(* [va check [PATH...]]: selected files are analysis roots; imports
   resolve and the dependency graph is analyzed with them. Plain
   check reports mandatory errors and enforced lint families;
   [--lint] adds every configured family, [--fix] implies [--lint]
   and applies verified machine fixes. Summary in batch mode
   distinguishes selected roots from dependency files. *)
let count_occurrences needle text =
  let ln = String.length needle and lt = String.length text in
  let rec go i acc =
    if i + ln > lt then acc
    else if String.sub text i ln = needle then go (i + ln) (acc + 1)
    else go (i + 1) acc
  in
  if ln = 0 then 0 else go 0 0

let check config =
  validate_sanitize config;
  let stdin_source = ref None in
  let selection_errors = ref [] in
  let selected_files = ref [] in
  let batch = ref false in
  let selection_kind = ref "stdin" in
  let roots =
    if List.mem "-" config.Cli.paths then (
      if List.length config.Cli.paths > 1 then (
        prerr_endline
          "error: `va check -` reads stdin alone; it cannot be mixed with \
           other paths";
        exit 2);
      match config.Cli.stdin_path with
      | None ->
          prerr_endline
            "error: `va check -` needs --stdin-path <PATH> to name the stdin \
             source, for example `va check - --stdin-path main.va`";
          exit 2
      | Some path ->
          stdin_source := Some (In_channel.input_all In_channel.stdin);
          [ path ])
    else
      let paths =
        List.map
          (fun path ->
            if
              Filename.basename path = "va.toml"
              && (not config.Cli.lint_fix) && Sys.file_exists path
            then Filename.dirname path
            else path)
          config.Cli.paths
      in
      match Driver_select.select ~command:"check" ~paths with
      | Error msg ->
          prerr_endline msg;
          exit 2
      | Ok selection ->
          selection_errors := selection.Driver_select.errors;
          selected_files := selection.Driver_select.files;
          batch := selection.batch;
          selection_kind :=
            String.concat "+"
              (List.map
                 (function
                   | Driver_select.File -> "file"
                   | Driver_select.Folder -> "folder"
                   | Driver_select.Package -> "package")
                 selection.kinds);
          List.iter prerr_endline selection.errors;
          if selection.batch && not config.Cli.quiet then
            List.iter
              (fun path ->
                prerr_endline ("note: skipped symlinked directory " ^ path))
              selection.skipped_symlinks;
          selection.roots
  in
  (* [va check --fix va.toml] is the manifest migration the deleted
     [va fix va.toml] performed. *)
  let manifest_fixed = ref false in
  let roots =
    List.filter
      (fun path ->
        if Filename.basename path = "va.toml" && config.Cli.lint_fix then (
          manifest_fixed := true;
          match read_source path with
          | Error _ ->
              prerr_endline (Driver_select.missing_message path);
              selection_errors := path :: !selection_errors;
              false
          | Ok text ->
              let fixed = Driver_package_model.fix_manifest_text text in
              if config.Cli.dry_run then print_string fixed
              else if fixed <> text then Driver_package.write_file path fixed;
              if not config.Cli.quiet then
                Printf.eprintf "%s manifest fixes in %s\n"
                  (if config.Cli.dry_run then "would apply" else "applied")
                  path;
              false)
        else true)
      roots
  in
  if roots = [] && !selection_errors = [] && !manifest_fixed then exit 0;
  if roots = [] && !selection_errors = [] then (
    prerr_endline
      "error: no entry point found for `va check`. Pass a path, for example \
       `va check main.va`, or set `entry` in va.toml";
    exit 2);
  match Driver_target.check_plan config with
  | Error msg -> fail config msg
  | Ok plan ->
      List.iter prerr_endline plan.Driver_target.plan_notes;
      let roots =
        List.filter
          (fun path ->
            !stdin_source <> None
            || List.exists
                 (fun target -> Discovery.accepts target path)
                 plan.plan_targets)
          roots
      in
      let matrix = List.length plan.plan_targets > 1 in
      let failures = ref [] in
      let warning_sink = ref [] in
      let dependencies = ref [] in
      let fixes_applied = ref 0 in
      let fixes_unfixable = ref 0 in
      let selected_lint_errors = ref 0 in
      let linted_files = ref [] in
      let noted_unfixable = ref [] in
      let note_unfixable file (d : Diagnostic.t) =
        let key = (canonical_path file, d.code, d.message) in
        if not (List.mem key !noted_unfixable) then (
          noted_unfixable := key :: !noted_unfixable;
          fixes_unfixable := !fixes_unfixable + 1;
          if not config.Cli.quiet then
            Printf.eprintf
              "note: no machine fix applied for %s in %s (%s); fix it by hand\n"
              d.code file d.message)
      in
      let run_root config path source =
        let source_cache = Hashtbl.create 64 in
        Hashtbl.replace source_cache path source;
        let diag_sink = ref [] in
        List.iter
          (fun target ->
            let triple = Target.target_name target in
            let profile =
              if config.Cli.verbose || Sys.getenv_opt "VA_CHECK_PROFILE" <> None
              then Some (Driver_timing.create ())
              else None
            in
            let t0 = Unix.gettimeofday () in
            let manifest_result =
              Driver_modules.manifest_check ~config ~target ~warning_sink path
            in
            let t1 = Unix.gettimeofday () in
            (match profile with
            | Some profile ->
                Driver_timing.record profile Driver_timing.Manifest
                  ~stdlib:false (t1 -. t0)
            | None -> ());
            let result =
              match manifest_result with
              | Error msg -> Error msg
              | Ok _ -> (
                  match
                    load_hir ~config ~source_cache ~warning_sink ~diag_sink
                      ~linted_sink:linted_files ?profile
                      ~load_cache:(Hashtbl.create 64) ~roots:Driver_reach.Check
                      ~check_deps:config.Cli.check_deps ~target ~visited:[]
                      ~file:path source
                  with
                  | Error msg -> Error msg
                  | Ok (_hir, mirs, imports) -> (
                      List.iter
                        (fun (_, dep_path, _) ->
                          let key = canonical_path dep_path in
                          if
                            (not (List.mem key !dependencies))
                            && not
                                 (List.exists
                                    (fun root -> canonical_path root = key)
                                    roots)
                          then dependencies := key :: !dependencies)
                        imports;
                      if Sys.getenv_opt "VA_VERIFY_UB_FREE" <> Some "1" then
                        Ok ()
                      else
                        let mir = Driver_merge.merge_mir mirs in
                        let has_main =
                          List.exists
                            (fun (fn : Va_mir.Mir.fn) ->
                              fn.Va_mir.Mir.fname = "main")
                            mir.Va_mir.Mir.mfns
                        in
                        let mir =
                          if has_main then Driver_prune.prune_mir mir else mir
                        in
                        let ir =
                          Va_codegen.emit_module ~source:(path, source)
                            ~debug_info:
                              (config.Cli.debug_info
                              || config.Cli.optimize = Target.Debug)
                            ~sanitize:(sanitize_set config) ~target mir
                        in
                        let ir =
                          if has_main then Driver_prune.prune_ir ir else ir
                        in
                        match Va_codegen.check_llvm_ir ir with
                        | Ok () -> Ok ()
                        | Error msg ->
                            Error
                              (Printf.sprintf
                                 "error: verify_ub_free failed for %s: %s \
                                  (this is a compiler bug, please report it)"
                                 triple msg)))
            in
            (match profile with
            | None -> ()
            | Some profile ->
                let total = (Unix.gettimeofday () -. t0) *. 1000.0 in
                let manifest = (t1 -. t0) *. 1000.0 in
                let load = Driver_timing.load_seconds profile *. 1000.0 in
                let typecheck =
                  Driver_timing.typecheck_seconds profile *. 1000.0
                in
                let mir = Driver_timing.mir_seconds profile *. 1000.0 in
                let other =
                  max 0.0 (total -. manifest -. load -. typecheck -. mir)
                in
                if Sys.getenv_opt "VA_CHECK_PROFILE" <> None then
                  Printf.eprintf
                    "profile %s manifest %.1fms load %.1fms typecheck %.1fms \
                     mir %.1fms other %.1fms total %.1fms\n\
                     %!"
                    triple manifest load typecheck mir other total;
                if config.Cli.verbose then
                  prerr_endline
                    ((if matrix then triple ^ " " else "")
                    ^ Driver_timing.format profile
                        ~total:(Unix.gettimeofday () -. t0)));
            match result with
            | Ok () ->
                if matrix && not config.Cli.quiet then
                  Printf.printf "check %s ok\n%!" triple
            | Error msg -> failures := (triple, msg) :: !failures)
          plan.plan_targets;
        !diag_sink
      in
      List.iter
        (fun path ->
          let source_result =
            match !stdin_source with
            | Some source -> Ok source
            | None -> read_source path
          in
          match source_result with
          | Error _ ->
              prerr_endline (Driver_select.missing_message path);
              selection_errors := path :: !selection_errors
          | Ok source ->
              if config.Cli.lint_fix then (
                if !stdin_source = None && not config.Cli.dry_run then
                  Driver_tooling.fix_methods
                    { config with Cli.source = Some path };
                let source =
                  if !stdin_source = None && not config.Cli.dry_run then
                    match read_source path with
                    | Ok reread -> reread
                    | Error _ -> source
                  else source
                in
                (* Bounded fixpoint: each pass collects fixable
                   diagnostics, applies non-overlapping fixes, and
                   re-checks the fixed source as verification. The
                   final pass reports what remains, fixable or not;
                   unfixable findings are named, never skipped. *)
                let rec pass remaining source =
                  let failures_before = List.length !failures in
                  let sink_before = List.length !warning_sink in
                  let diags = run_root config path source in
                  (* Fixes group by the file each diagnostic belongs
                     to: the root and every own-package import. *)
                  let by_file =
                    List.fold_left
                      (fun acc (file, (d : Diagnostic.t)) ->
                        if d.fix = None then acc
                        else
                          match List.assoc_opt file acc with
                          | Some ds ->
                              (file, d :: ds) :: List.remove_assoc file acc
                          | None -> acc @ [ (file, [ d ]) ])
                      [] diags
                  in
                  let results =
                    List.filter_map
                      (fun (file, ds) ->
                        let text =
                          if canonical_path file = canonical_path path then
                            Some source
                          else
                            match read_source file with
                            | Ok text -> Some text
                            | Error _ -> None
                        in
                        match text with
                        | None -> None
                        | Some text ->
                            let fixed, applied =
                              Driver_tooling.apply_fixes text ds
                            in
                            if applied > 0 && fixed <> text then
                              Some (file, fixed, applied)
                            else None)
                      by_file
                  in
                  let applied =
                    List.fold_left (fun acc (_, _, n) -> acc + n) 0 results
                  in
                  let unfixable =
                    List.filter
                      (fun (_, (d : Diagnostic.t)) ->
                        d.fix = None
                        && Va_base.Lint_family.of_code d.code <> None)
                      diags
                  in
                  if applied > 0 && config.Cli.dry_run then (
                    (* Dry run previews one pass: the fixed source is
                       not written, so re-checking it would read the
                       old file back through module-group expansion. *)
                    fixes_applied := !fixes_applied + applied;
                    List.iter
                      (fun (file, _, n) ->
                        if not config.Cli.quiet then
                          Printf.eprintf "would apply %d fix%s in %s\n" n
                            (if n = 1 then "" else "es")
                            file)
                      results;
                    List.iter (fun (file, d) -> note_unfixable file d) unfixable)
                  else if applied > 0 && remaining > 0 then (
                    fixes_applied := !fixes_applied + applied;
                    failures :=
                      List.filteri
                        (fun i _ ->
                          i >= List.length !failures - failures_before)
                        !failures;
                    warning_sink :=
                      List.filteri (fun i _ -> i < sink_before) !warning_sink;
                    List.iter
                      (fun (file, fixed, n) ->
                        if !stdin_source = None then
                          Out_channel.with_open_bin file (fun oc ->
                              Out_channel.output_string oc fixed);
                        if not config.Cli.quiet then
                          Printf.eprintf "applied %d fix%s in %s\n" n
                            (if n = 1 then "" else "es")
                            file)
                      results;
                    let source =
                      match
                        List.find_opt
                          (fun (file, _, _) ->
                            canonical_path file = canonical_path path)
                          results
                      with
                      | Some (_, fixed, _) -> fixed
                      | None -> source
                    in
                    pass (remaining - 1) source)
                  else
                    List.iter (fun (file, d) -> note_unfixable file d) unfixable
                in
                pass 4 source)
              else ignore (run_root config path source))
        roots;
      (* [--lint]/[--fix] cover every selected package or folder
         file, not only the entry root and its import graph: a
         scratch or helper file nobody imports yet still lints.
         Plain check keeps its graph-only surface. Files already
         linted as roots are skipped; imported own-package files
         were linted in the graph and their text dedupes in the
         warning sink, while fixes below see the post-fix source. *)
      if (config.Cli.lint || config.Cli.lint_fix) && !stdin_source = None then
        List.iter
          (fun file ->
            if
              Filename.check_suffix file ".va"
              && (not
                    (List.exists
                       (fun root -> canonical_path root = canonical_path file)
                       roots))
              && not
                   (List.exists
                      (fun seen -> canonical_path seen = canonical_path file)
                      !linted_files)
            then
              match read_source file with
              | Error _ -> ()
              | Ok initial ->
                  let target = List.hd plan.plan_targets in
                  let levels =
                    match
                      Driver_lint_config.for_file_with_cli file config.Cli.warn
                    with
                    | Ok levels -> levels
                    | Error _ -> Driver_lint_config.cli_only config.Cli.warn
                  in
                  let rec lint_pass remaining source =
                    let parse_broken =
                      snd (Va_syntax.Parser.parse_file_recover target source)
                      <> []
                    in
                    let lint = Driver_lint.lint_source levels target source in
                    let lint =
                      if parse_broken then
                        List.map
                          (fun (d : Diagnostic.t) -> { d with fix = None })
                          lint
                      else lint
                    in
                    let kept, promoted =
                      Driver_diag.apply_warning_policy ~levels (Some config)
                        lint
                    in
                    let fixable =
                      List.filter (fun (d : Diagnostic.t) -> d.fix <> None) kept
                    in
                    let fixed, applied =
                      if config.Cli.lint_fix then
                        Driver_tooling.apply_fixes source fixable
                      else (source, 0)
                    in
                    if applied > 0 && fixed <> source && config.Cli.dry_run then (
                      fixes_applied := !fixes_applied + applied;
                      if not config.Cli.quiet then
                        Printf.eprintf "would apply %d fix%s in %s\n" applied
                          (if applied = 1 then "" else "es")
                          file;
                      List.iter
                        (fun (d : Diagnostic.t) ->
                          if
                            d.fix = None
                            && Va_base.Lint_family.of_code d.code <> None
                          then note_unfixable file d)
                        kept;
                      if kept <> [] then (
                        selected_lint_errors :=
                          !selected_lint_errors
                          + List.length
                              (List.filter
                                 (fun (d : Diagnostic.t) ->
                                   d.severity = Diagnostic.Error)
                                 kept)
                          + if promoted then 1 else 0;
                        if not config.Cli.quiet then
                          sink_add warning_sink
                            (Driver_diag.format_diagnostics ~config ~file
                               ~source ~segments:[] kept)
                            kept))
                    else if applied > 0 && fixed <> source && remaining > 0 then (
                      fixes_applied := !fixes_applied + applied;
                      Out_channel.with_open_bin file (fun oc ->
                          Out_channel.output_string oc fixed);
                      if not config.Cli.quiet then
                        Printf.eprintf "applied %d fix%s in %s\n" applied
                          (if applied = 1 then "" else "es")
                          file;
                      lint_pass (remaining - 1) fixed)
                    else (
                      if config.Cli.lint_fix then
                        List.iter
                          (fun (d : Diagnostic.t) ->
                            if
                              d.fix = None
                              && Va_base.Lint_family.of_code d.code <> None
                            then note_unfixable file d)
                          kept;
                      if kept <> [] then (
                        selected_lint_errors :=
                          !selected_lint_errors
                          + List.length
                              (List.filter
                                 (fun (d : Diagnostic.t) ->
                                   d.severity = Diagnostic.Error)
                                 kept)
                          + if promoted then 1 else 0;
                        if not config.Cli.quiet then
                          sink_add warning_sink
                            (Driver_diag.format_diagnostics ~config ~file
                               ~source ~segments:[] kept)
                            kept))
                  in
                  lint_pass 4 initial)
          !selected_files;
      List.iter
        (fun (text, _, _) ->
          match config.Cli.message_format with
          | `Json -> prerr_endline text
          | `Human -> Driver_style.print_diagnostic config.Cli.color text)
        !warning_sink;
      let failures = List.rev !failures in
      let grouped =
        List.fold_left
          (fun acc (triple, msg) ->
            match List.assoc_opt msg acc with
            | Some triples ->
                (msg, triples @ [ triple ]) :: List.remove_assoc msg acc
            | None -> acc @ [ (msg, [ triple ]) ])
          [] failures
      in
      let strip_ansi text =
        let buf = Buffer.create (String.length text) in
        let rec go i =
          if i < String.length text then
            if
              text.[i] = '\027'
              && i + 1 < String.length text
              && text.[i + 1] = '['
            then (
              let j = ref (i + 2) in
              while
                !j < String.length text
                && not (text.[!j] >= '@' && text.[!j] <= '~')
              do
                incr j
              done;
              go (!j + 1))
            else (
              Buffer.add_char buf text.[i];
              go (i + 1))
        in
        go 0;
        Buffer.contents buf
      in
      (* Errors in a failure message: rendered diagnostics carry
         [error[CODE]] headlines (ANSI-stripped first) or one JSON
         object per diagnostic. The synthetic deny/-Werror message
         adds nothing: those findings are already counted in the
         warning sink at their own severity. Any other failure
         message is one error. *)
      let failure_errors msg =
        let plain = strip_ansi msg in
        if
          plain
          = "error: lint diagnostics at deny or forbid level, or warnings \
             promoted by -Werror"
        then 0
        else
          let counted =
            count_occurrences "error[" plain
            + count_occurrences "\"schema\":1,\"severity\":\"error\"" plain
          in
          max 1 counted
      in
      let shown_errors = ref 0 in
      let truncated = ref false in
      List.iter
        (fun (msg, triples) ->
          let count = failure_errors msg in
          if
            config.Cli.error_limit > 0
            && !shown_errors >= config.Cli.error_limit
          then truncated := true
          else (
            shown_errors := !shown_errors + count;
            if matrix then
              prerr_endline ("check " ^ String.concat ", " triples ^ " failed:");
            match config.Cli.message_format with
            | `Json -> prerr_endline msg
            | `Human -> Driver_style.print_diagnostic config.Cli.color msg))
        grouped;
      let sink_errors, warning_count =
        List.fold_left
          (fun (errors, warnings) (_, e, w) -> (errors + e, warnings + w))
          (0, 0) !warning_sink
      in
      let error_count =
        List.fold_left
          (fun acc (msg, _) -> acc + failure_errors msg)
          sink_errors grouped
      in
      if !batch && not config.Cli.quiet then
        Printf.eprintf
          "check: %s, %d selected, %d dependencies, %d errors, %d warnings%s%s\n"
          !selection_kind (List.length roots)
          (List.length !dependencies)
          error_count warning_count
          (if config.Cli.lint_fix then
             Printf.sprintf ", %d fixes %s, %d unfixable" !fixes_applied
               (if config.Cli.dry_run then "previewed" else "applied")
               !fixes_unfixable
           else "")
          (if !truncated then
             "; diagnostics truncated by --error-limit (pass --error-limit=0 \
              to show all)"
           else "");
      if !selection_errors <> [] then exit 2
      else if failures <> [] || !selected_lint_errors > 0 then exit 1

let explain config =
  match config.Cli.source with
  | None ->
      prerr_endline
        "error: va explain needs a diagnostic CODE, for example `va explain \
         E0307`";
      exit 2
  | Some code -> (
      match Diagnostic.explain code with
      | Some text ->
          let on = Driver_style.enabled config.Cli.color Unix.stdout in
          Printf.printf "%s\n%s\n" (Driver_style.bold on code) text
      | None ->
          let suggestion =
            Cli_help.suggest code Va_base.Diagnostic.known_codes
          in
          prerr_endline
            ("error: unknown diagnostic code " ^ code
            ^
            match suggestion with
            | Some s -> ". Did you mean " ^ s ^ "?"
            | None -> "");
          exit 1)

(* Test/bench runner (D-TOO-3): each test/bench item is renamed to a
   function and run in its own process via a synthesized main, so a panic
   in one test does not hide the rest. *)
let test_items = Driver_cases_parse.test_items
let rename_tests = Driver_cases_parse.rename_tests

let run_cases config ~bench =
  Driver_runner.run_cases ~validate_sanitize ~target_of_config ~entry_path
    ~read_source ~fail
    ~compile_source:(fun ~config ~file ~target source ->
      compile_source ~config ~roots:Driver_reach.Check ~file ~target source)
    ~default_output:(fun ~target ~file ->
      Filename.concat
        (Filename.get_temp_dir_name ())
        (Filename.remove_extension
           (default_output ~target ~file ~package_build:false)
        ^ "-test-"
        ^ string_of_int (Unix.getpid ())
        ^ exe_extension target))
    ~run_program:(fun path -> run_program ~color:config.Cli.color path)
    config ~bench

let fmt config =
  Driver_fmt_cmd.fmt ~target_of_config ~read_source ~fail:(fail config) config

(* Tooling (D-TOO-1/6/8/9): doc generation, lint, package scaffold,
   minimal LSP over stdio, and fix (formatter + machine-applicable
   lint fixes). *)
let lsp config =
  Driver_lsp.run
    ~target:(target_of_config_lenient config)
    ~format_source:Driver_format.format_source

let run () =
  match Cli.eval () with
  | Cli.Help | Cli.Version -> exit 0
  | Cli.Invalid_cli -> exit 2 (* D-RUN-3 usage error *)
  | Cli.Config config -> (
      if
        (config.dump_mir || config.dump_llvm || config.dump_asm
       || config.dump_builtin)
        && config.command <> Cli.Dump
      then
        fail config "--mir/--llvm/--asm/--builtin are only valid with va dump";
      match config.command with
      | Cli.Build -> (
          match build config with Ok () -> () | Error msg -> fail config msg)
      | Cli.Run -> (
          match build config with
          | Error msg -> fail config msg
          | Ok () ->
              let target = target_of_config config in
              let file = entry_path config ~command:"run" ~allow_lib:false in
              exit
                (run_program ~args:config.Cli.run_args ~color:config.Cli.color
                   (output_path config ~target ~file)))
      | Cli.Dump -> dump config
      | Cli.Lex -> (
          if List.mem "-" config.Cli.paths then (
            prerr_endline
              "error: `va lex -` does not read stdin; stdin source \
               belongs                to `va fmt -` and `va check - \
               --stdin-path <PATH>`";
            exit 2);
          match Driver_select.select ~command:"lex" ~paths:config.Cli.paths with
          | Error msg ->
              prerr_endline msg;
              exit 2
          | Ok selection ->
              let codes =
                List.map
                  (fun path ->
                    if selection.batch then Printf.eprintf "==> %s <==\n" path;
                    lex_source config path)
                  selection.roots
              in
              if selection.errors <> [] then exit 2
              else if List.mem 1 codes then exit 1)
      | Cli.Check -> check config
      | Cli.Explain -> explain config
      | Cli.Test -> run_cases config ~bench:false
      | Cli.Bench -> run_cases config ~bench:true
      | Cli.Fmt -> fmt config
      | Cli.Doc -> Driver_tooling.doc config
      | Cli.New -> Driver_tooling.new_package config
      | Cli.Init -> Driver_tooling.init_package config
      | Cli.Env -> (
          let exe_dir = Filename.dirname Sys.argv.(0) in
          let lib =
            match Sys.getenv_opt "VA_LIB" with
            | Some dir -> dir
            | None -> Filename.concat (Filename.dirname exe_dir) "lib/va"
          in
          let cache =
            match Sys.getenv_opt "XDG_CACHE_HOME" with
            | Some dir -> Filename.concat dir "va"
            | None -> (
                match Sys.getenv_opt "HOME" with
                | Some home -> Filename.concat home ".cache/va"
                | None -> ".cache/va")
          in
          Printf.printf "version: %s\n" Cli.version;
          Printf.printf "lib: %s\n" lib;
          Printf.printf "std: %s\n" (Filename.concat lib "std");
          Printf.printf "cache: %s\n" cache;
          match Driver_target.resolve config with
          | Error msg -> fail config msg
          | Ok resolution ->
              List.iter print_endline (Driver_target.describe resolution))
      | Cli.Targets ->
          (* Every arch/OS pair with its default ABI, plus the explicit
             libc and no-CRT variants a program can opt into. The
             optimize value is the one selected for this invocation. *)
          let optimize =
            Va_base.Target.optimize_to_string config.Cli.optimize
          in
          List.iter
            (fun arch ->
              List.iter
                (fun os ->
                  let abis =
                    match os with
                    | Va_base.Target.Linux ->
                        [ Va_base.Target.Abi_none; Gnu; Musl ]
                    | Va_base.Target.Windows ->
                        [ Va_base.Target.Msvc; Abi_none ]
                    | Va_base.Target.Macos | Va_base.Target.Freebsd
                    | Va_base.Target.Wasi | Va_base.Target.Freestanding ->
                        [ Va_base.Target.Abi_none ]
                  in
                  List.iter
                    (fun abi ->
                      let target = Va_base.Target.make ~arch ~os ~abi in
                      Printf.printf "%s (abi: %s, optimize: %s)\n"
                        (Va_base.Target.target_name target)
                        (Va_base.Target.abi_to_string abi)
                        optimize)
                    abis)
                Va_base.Target.all_os)
            Va_base.Target.all_arch
      | Cli.Completions -> (
          match config.Cli.source with
          | Some shell -> (
              match Cli_complete.script shell with
              | Some script -> print_string script
              | None ->
                  prerr_endline
                    ("error: unknown shell `" ^ shell
                   ^ "`: expected bash, zsh, or fish");
                  exit 2)
          | None ->
              prerr_endline
                "error: va completions needs a shell: bash, zsh, or fish";
              exit 2)
      | Cli.Lsp -> lsp config
      | Cli.Package -> (
          let path = Option.value config.Cli.source ~default:(Sys.getcwd ()) in
          match Driver_package_model.resolve_for_file path with
          | Ok (Some pkg) ->
              let esc t = String.concat "\\\"" (String.split_on_char '"' t) in
              let opt = function
                | None -> "null"
                | Some v -> "\"" ^ esc v ^ "\""
              in
              Printf.printf
                "{\"root\":%s,\"manifest\":%s,\"name\":%s,\"entry\":%s,\"bin\":%s,\"library_only\":%b,\"identity\":%s,\"diagnostics\":[%s]}\n"
                (opt (Some pkg.proot))
                (opt (Some pkg.pmanifest_path))
                (opt pkg.pmanifest.mname) (opt pkg.pentry) (opt pkg.pbin)
                (pkg.pbin = None) (opt (Some pkg.pidentity))
                (String.concat ","
                   (List.map (fun d -> opt (Some d)) pkg.pdiagnostics))
          | Ok None ->
              prerr_endline "error: no va.toml found for this path";
              exit 1
          | Error msg -> fail config msg)
      | Cli.Add -> (
          match (config.Cli.source, config.Cli.extra) with
          | Some name, Some path -> (
              match Driver_package_ops.add_dep (Sys.getcwd ()) name path with
              | Ok msg -> print_endline msg
              | Error msg -> fail config msg)
          | _ ->
              prerr_endline
                "error: va add needs NAME and PATH, for example `va add mylib \
                 ../mylib`";
              exit 2)
      | Cli.Remove -> (
          match config.Cli.source with
          | Some name -> (
              match Driver_package_ops.remove_dep (Sys.getcwd ()) name with
              | Ok msg -> print_endline msg
              | Error msg -> fail config msg)
          | None ->
              prerr_endline
                "error: va remove needs NAME, for example `va remove mylib`";
              exit 2)
      | Cli.Update -> (
          match Driver_package_ops.update (Sys.getcwd ()) with
          | Ok msg -> print_endline msg
          | Error msg -> fail config msg)
      | Cli.Publish -> (
          match
            Driver_registry.publish ~cwd:(Sys.getcwd ())
              ~dry_run:config.Cli.dry_run ~registry:config.Cli.registry
          with
          | Ok msg -> print_endline msg
          | Error msg -> fail config msg))
