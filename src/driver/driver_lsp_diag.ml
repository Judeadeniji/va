open Va_base

(* Cache shape and bounds live in [Driver_lsp_diag_cache]. *)
include Driver_lsp_diag_cache

(* Diagnostics with compiler parity: mirror the HIR stage of
   [Driver.load_hir], which is what [va check] runs, instead of
   approximating it. Keep this loader in step with [load_hir]:
   resolution order, transitive flattening, canonical identity,
   reachability demand (own-package declarations are all roots,
   dependencies are lazy: only reached declarations are analyzed),
   and the dependency declaration merge before MIR lowering all
   matter for member resolution at depth. Editor-specific
   differences are documented in the .mli. *)

include Driver_lsp_diag_resolve

let max_depth = 256

let rec load_module ctx ~stack ~depth ~demand ~extra ~file ~canonical source =
  if List.mem canonical stack then
    Broken
      {
        hir = None;
        diags =
          [
            Diagnostic.error ~code:"E0203"
              (Printf.sprintf
                 "these files import each other in a circle involving %s. \
                  Break the circle by moving the shared code into a third file"
                 file);
          ];
        wrap = false;
        tainted = true;
      }
  else if depth > max_depth then
    Broken
      {
        hir = None;
        diags =
          [
            Diagnostic.error ~code:"E0203"
              "imports are nested too deeply to analyze in the editor. Check \
               for an import cycle, or run `va check` for the full diagnostic";
          ];
        wrap = false;
        tainted = true;
      }
  else
    (* [va check] roots: every own-package declaration is analyzed,
       dependencies only as reached. A module reached again under a
       wider demand is re-analyzed under the union, as in
       [Driver.load_hir]'s load cache. *)
    let own = package_identity_memoized ctx file = ctx.root_package in
    let demand = if own then Driver_reach.All else demand in
    match Hashtbl.find_opt ctx.memo canonical with
    | Some (have, outcome) when Driver_reach.demand_covers have demand ->
        outcome
    | previous ->
        let demand =
          match previous with
          | Some (have, _) -> Driver_reach.demand_union have demand
          | None -> demand
        in
        let outcome =
          load_module_uncached ctx ~stack:(canonical :: stack) ~depth ~own
            ~demand ~extra ~file ~canonical source
        in
        (match outcome with
        | Broken { tainted = true; _ } -> ()
        | _ -> Hashtbl.replace ctx.memo canonical (demand, outcome));
        outcome

and load_module_uncached ctx ~stack ~depth ~own ~demand ~extra ~file ~canonical
    source =
  let facts = Driver_lsp_facts.of_source ctx.cache.facts ctx.target source in
  let literals = facts.literals in
  (* Plan on the recovered parse too: while the document is broken,
     demand from the recovered AST still prunes dependencies, where
     [Driver.load_hir] would load them whole. A reference recovery
     dropped only loses a dependency diagnostic the parse error
     already overshadows. *)
  let reach_plan =
    Driver_reach.plan ~roots:Driver_reach.Check ~own ~demand ~extra facts.parsed
  in
  let demand_for literal =
    List.fold_left
      (fun acc (lit, d) ->
        if lit = literal then Driver_reach.demand_union acc d else acc)
      (Driver_reach.Names []) reach_plan.Driver_reach.import_demands
  in
  let anchor_of literal =
    match List.find_opt (fun (lit, _) -> lit = literal) facts.import_sites with
    | Some (_, span) -> span
    | None -> Span.make 0 0
  in
  let edge_diag literal (broken : broken) =
    let span = anchor_of literal in
    match first_error broken.diags with
    | None ->
        Diagnostic.error ~code:"E0202" ~span
          (Printf.sprintf "import \"%s\" could not be loaded" literal)
    | Some first ->
        let code = if first.code = "" then "E0202" else first.code in
        let message =
          if
            broken.wrap
            && not
                 (String.starts_with
                    ~prefix:"these files import each other in a circle"
                    first.message)
          then
            Printf.sprintf "import \"%s\" could not be loaded: %s" literal
              first.message
          else first.message
        in
        Diagnostic.error ~code ~span message
  in
  (* Resolve and load every direct dependency in source order,
     collecting one edge diagnostic per broken import instead of
     typechecking against a holed module table, which is what turned
     one broken dependency into a cascade of missing members. *)
  let direct, flat_parts, fingerprints, edge_diags, tainted =
    List.fold_left
      (fun (direct, flat_parts, fingerprints, edge_diags, tainted) literal ->
        match resolve_literal ctx ~from_file:file literal with
        | Backed ->
            ( direct,
              flat_parts,
              ("backed:" ^ literal) :: fingerprints,
              edge_diags,
              tainted )
        | Failed broken ->
            ( direct,
              flat_parts,
              fingerprints,
              edge_diag literal broken :: edge_diags,
              tainted || broken.tainted )
        | Resolved (path, dep_canonical) -> (
            ctx.dep_paths := normalize_path path :: !(ctx.dep_paths);
            let dep_own =
              package_identity_memoized ctx path = ctx.root_package
            in
            let dep_demand =
              if dep_own then Driver_reach.All else demand_for literal
            in
            if (not dep_own) && dep_demand = Driver_reach.Names [] then
              (* Unused dependency import: resolution and boundary
                 checks already ran; the package is not loaded, as in
                 [Driver.load_hir]. A cycle is still a cycle. *)
              if List.mem dep_canonical stack then
                let broken =
                  {
                    hir = None;
                    diags =
                      [
                        Diagnostic.error ~code:"E0203"
                          (Printf.sprintf
                             "these files import each other in a circle \
                              involving %s. Break the circle by moving the \
                              shared code into a third file"
                             path);
                      ];
                    wrap = false;
                    tainted = true;
                  }
                in
                ( direct,
                  flat_parts,
                  fingerprints,
                  edge_diag literal broken :: edge_diags,
                  true )
              else
                ( direct,
                  flat_parts,
                  ("unused:" ^ literal ^ "\x00" ^ dep_canonical) :: fingerprints,
                  edge_diags,
                  tainted )
            else
              match read_source ctx path with
              | Error () ->
                  let broken =
                    {
                      hir = None;
                      diags =
                        [
                          Diagnostic.error ~code:"E0202"
                            (Printf.sprintf
                               "import \"%s\" could not be read from %s" literal
                               path);
                        ];
                      wrap = false;
                      tainted = false;
                    }
                  in
                  ( direct,
                    flat_parts,
                    fingerprints,
                    edge_diag literal broken :: edge_diags,
                    tainted )
              | Ok dep_source -> (
                  match
                    load_module ctx ~stack ~depth:(depth + 1) ~demand:dep_demand
                      ~extra:
                        (match dep_demand with
                        | Driver_reach.Names names -> names
                        | Driver_reach.All -> extra)
                      ~file:path ~canonical:dep_canonical dep_source
                  with
                  | Loaded (dep, fingerprint) ->
                      let entry =
                        {
                          literal;
                          canonical = dep_canonical;
                          path;
                          hir = dep.hir;
                        }
                      in
                      ( entry :: direct,
                        (entry :: dep.flat) :: flat_parts,
                        (literal ^ "\x00" ^ dep_canonical ^ "\x00" ^ fingerprint)
                        :: fingerprints,
                        edge_diags,
                        tainted )
                  | Compiler_backed ->
                      ( direct,
                        flat_parts,
                        ("backed:" ^ literal) :: fingerprints,
                        edge_diags,
                        tainted )
                  | Broken broken ->
                      ( direct,
                        flat_parts,
                        fingerprints,
                        edge_diag literal broken :: edge_diags,
                        tainted || broken.tainted ))))
      ([], [], [], [], false) literals
  in
  if edge_diags <> [] then
    Broken { hir = None; diags = List.rev edge_diags; wrap = true; tainted }
  else
    (* A dependency widened by a later sibling subtree replaces the
       narrower snapshot an earlier importer captured. *)
    let refresh entry =
      match Hashtbl.find_opt ctx.memo entry.canonical with
      | Some (_, Loaded (loaded, _)) -> { entry with hir = loaded.hir }
      | _ -> entry
    in
    let direct = List.rev_map refresh direct in
    let flat_parts = List.map (List.map refresh) flat_parts in
    (* Direct imports first, as in Driver.load_hir: a relative
       literal such as [./internal] names different files in
       different packages, and a transitive entry must never shadow
       this file's own direct import of the same literal. *)
    let flat =
      Driver_lsp_diag_util.dedupe_entries
        (fun entry -> (entry.literal, entry.canonical))
        (direct @ List.concat (List.rev flat_parts))
    in
    let fingerprint =
      Digest.to_hex
        (Digest.string
           (canonical ^ "\x00"
           ^ Driver_reach.demand_key demand
           ^ "\x00" ^ source ^ "\x00"
           ^ String.concat "\x00" (List.rev fingerprints)))
    in
    let cache_key =
      canonical ^ "\x00" ^ fingerprint
      ^
      if depth = 0 then
        Driver_lsp_diag_util.root_cache_suffix ~include_tests:ctx.include_tests
          ~lint_levels:ctx.lint_levels
      else ""
    in
    match Driver_lsp_cache.find_opt ctx.cache.table cache_key with
    | Some loaded -> Loaded (loaded, fingerprint)
    | None -> (
        let imports =
          List.map
            (fun entry ->
              ( entry.literal,
                entry.canonical,
                package_identity_memoized ctx file
                = package_identity_memoized ctx entry.path,
                entry.hir ))
            flat
        in
        match
          match facts.parse_diags with
          | _ :: _ as diags -> Error diags
          | [] ->
              Va_hir.lower_parsed_with_imports ~target:ctx.target
                ~name:canonical
                ~include_tests:(depth = 0 && ctx.include_tests)
                ~imports reach_plan.Driver_reach.file
        with
        | Error diags ->
            Broken { hir = None; diags; wrap = true; tainted = false }
        | Ok hir -> (
            match Va_mir.lower_module_with_warnings ~target:ctx.target hir with
            | Error diags ->
                Broken { hir = Some hir; diags; wrap = true; tainted = false }
            | Ok (_, mir_warnings) -> (
                let merged =
                  Driver_lsp_diag_util.merge_dep_decls
                    (List.map (fun e -> (e.canonical, e.hir)) direct)
                    hir
                in
                (* With no imported declarations the merged HIR is the
                   HIR just lowered; lowering it again only repeats
                   the same checks. [Driver.load_hir] skips the same
                   way. *)
                match
                  if
                    List.length merged.Va_hir.Hir.mitems
                    = List.length hir.Va_hir.Hir.mitems
                  then Ok ((), [])
                  else
                    match
                      Va_mir.lower_module_with_warnings ~target:ctx.target
                        merged
                    with
                    | Ok (_, warnings) -> Ok ((), warnings)
                    | Error diags -> Error diags
                with
                | Error diags ->
                    Broken
                      { hir = Some merged; diags; wrap = true; tainted = false }
                | Ok _ ->
                    let hir = merged in
                    (* External diagnostics go through the same allow
                       records; what remains rides in [mir_warnings]. *)
                    let unused, mir_warnings =
                      if depth = 0 then
                        Driver_lint.lint_file_with ctx.lint_levels facts.parsed
                          (hir.Va_hir.Hir.mwarnings @ mir_warnings)
                      else ([], hir.Va_hir.Hir.mwarnings @ mir_warnings)
                    in
                    let loaded = { hir; flat; mir_warnings; unused } in
                    Driver_lsp_cache.replace ctx.cache.table cache_key loaded;
                    Loaded (loaded, fingerprint))))

let root_canonical ctx file =
  match Driver_modules.stdlib_entry_identity_of_path file with
  | Some identity -> identity
  | None -> (
      (* Editing a standard library file found through the workspace
         roots: give it its package identity so it analyzes as the
         package it is, with the same exemptions [va check] gives. *)
      let normalized = normalize_path file in
      match
        List.find_opt
          (fun literal ->
            match
              Driver_lsp_resolve.find_stdlib_package ~roots:ctx.roots
                ~from_file:file literal
            with
            | Some path -> normalize_path path = normalized
            | None -> false)
          Driver_modules.stdlib_names
      with
      | Some literal -> literal
      | None -> canonical_of_path file)

let raw_analysis_of ?(include_tests = false) ~cache ~roots ~documents ~uri
    target text =
  let file = Driver_lsp_decls.path_of_uri uri in
  let buffers =
    List.map
      (fun (doc_uri, doc_text) ->
        (normalize_path (Driver_lsp_decls.path_of_uri doc_uri), doc_text))
      documents
  in
  let lint_levels =
    Driver_lsp_diag_util.lint_levels_for ~normalize_path ~buffers file
  in
  let ctx =
    {
      lint_levels;
      target;
      roots;
      buffers;
      cache;
      root_package = Driver_modules.package_identity file;
      memo = Hashtbl.create 64;
      resolve_memo = Hashtbl.create 64;
      read_memo = Hashtbl.create 64;
      canonical_memo = Hashtbl.create 64;
      identity_memo = Hashtbl.create 64;
      dep_paths = ref [];
      include_tests;
    }
  in
  let canonical = root_canonical ctx file in
  let outcome =
    load_module ctx ~stack:[] ~depth:0 ~demand:Driver_reach.All ~extra:[] ~file
      ~canonical text
  in
  let dep_paths =
    let seen = ref [] in
    List.filter
      (fun path ->
        if List.mem path !seen then false
        else (
          seen := path :: !seen;
          true))
      !(ctx.dep_paths)
  in
  let hir =
    match outcome with
    | Loaded (loaded, _) -> Some loaded.hir
    | Compiler_backed -> None
    | Broken broken -> broken.hir
  in
  let diags =
    match outcome with
    | Loaded (loaded, _) ->
        Driver_lsp_diag_util.dedupe_and_level lint_levels
          (loaded.mir_warnings @ loaded.unused)
    | Compiler_backed -> []
    | Broken broken ->
        (* Parse errors and syntax lints stay visible even when a
           dependency is broken: an inline import is both a type
           error and the W0026 lint whose fix moves it to the top. *)
        let facts = Driver_lsp_facts.of_source cache.facts target text in
        let lint, kept_external =
          Driver_lint.lint_file_with lint_levels facts.parsed broken.diags
        in
        Driver_lsp_diag_util.dedupe_and_level lint_levels
          (facts.parse_diags @ kept_external @ lint)
  in
  (diags, dep_paths, hir)

let diagnostics_of ~cache ~roots ~documents ~uri target text =
  let diags, dep_paths, _hir =
    raw_analysis_of ~include_tests:true ~cache ~roots ~documents ~uri target
      text
  in
  (diags, dep_paths)

let analysis_of ?(recover = true) ?(include_tests = false) ~cache ~roots
    ~documents ~uri target text =
  let diags, dep_paths, hir =
    raw_analysis_of ~include_tests ~cache ~roots ~documents ~uri target text
  in
  match hir with
  | Some _ -> (diags, dep_paths, hir, [])
  | None when not recover -> (diags, dep_paths, None, [])
  | None ->
      let recovered_hir, regions =
        Driver_lsp_recover.cached ~table:cache.recovered target ~documents ~uri
          ~dep_paths ~text
          ~analyze:(fun next_text ->
            let documents =
              (uri, next_text) :: List.remove_assoc uri documents
            in
            let next_diags, _, next_hir =
              raw_analysis_of ~include_tests ~cache ~roots ~documents ~uri
                target next_text
            in
            (next_diags, next_hir))
          diags
      in
      (diags, dep_paths, recovered_hir, regions)
