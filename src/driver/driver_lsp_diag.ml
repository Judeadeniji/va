open Va_base

(* Diagnostics with compiler parity: mirror the HIR stage of
   [Driver.load_hir] (src/driver/driver.ml), which is what [va check]
   runs, instead of approximating it. The previous loader resolved
   only relative imports, dropped standard library and manifest
   dependencies, discarded transitive imports, and swallowed
   dependency errors, so the typechecker reported missing members
   for code the compiler accepts. Keep this loader in step with
   [load_hir]: resolution order, transitive flattening, canonical
   identity, and the dependency declaration merge before MIR
   lowering all matter for member resolution at depth.

   Editor-specific differences are deliberate and documented in the
   .mli: buffers win over disk, a broken dependency becomes one
   diagnostic on the import edge rather than aborting with the
   dependency's diagnostics, and unchanged subtrees are cached
   across calls so a keystroke does not re-lower the standard
   library. *)

type entry = {
  literal : string;
  canonical : string;
  path : string;
  hir : Va_hir.Hir.module_;
}

type loaded = {
  hir : Va_hir.Hir.module_;
  flat : entry list;
  mir_warnings : Diagnostic.t list;
  unused : Diagnostic.t list;
      (* Unused-declaration warnings, computed from the same parse
         that fed typechecking and only for the root document;
         empty for dependencies, whose warnings publish on
         themselves. *)
}

type cache = {
  table : (string, loaded) Driver_lsp_cache.t;
  facts : Driver_lsp_facts.table;
  recovered :
    (string, Va_hir.Hir.module_ option * Span.t list) Driver_lsp_cache.t;
      (* Partial-analysis results keyed by a fingerprint of the root
         text, the open buffers, and every dependency's contents, so
         repeated hover and hint requests on a broken file do not
         re-run the recovery rounds. *)
  type_analyses : (string, Driver_lsp_binding_tys.analysis) Driver_lsp_cache.t;
      (* Editor type display (hover types, inlay hints) keyed by a
         fingerprint of the document, every open buffer, the roots,
         and the target. Computing it re-resolves the import graph
         and re-reads every imported package's declarations, which
         measured over a second per request on a file importing
         collections; hover and inlay hints ask for it on every
         mouse move and keystroke. Buffer edits change the key, and
         [invalidate_type_analyses] drops it when files change on
         disk, so a hit is never stale. *)
}

(* Caps are memory bounds, sized to keep the standard library graph
   and the documents being edited resident while one-off entries
   cycle out least-recently-used first. A lowered root module
   carries its merged dependency declarations, so the module table
   is the expensive one and gets the tightest cap relative to what
   it holds. *)
let create_cache () =
  {
    table = Driver_lsp_cache.create ~cap:192;
    facts = Driver_lsp_facts.create_table ();
    recovered = Driver_lsp_cache.create ~cap:32;
    type_analyses = Driver_lsp_cache.create ~cap:32;
  }

let cached_type_analysis cache key =
  Driver_lsp_cache.find_opt cache.type_analyses key

let store_type_analysis cache key analysis =
  Driver_lsp_cache.replace cache.type_analyses key analysis

let invalidate_type_analyses cache = Driver_lsp_cache.clear cache.type_analyses

type broken = {
  hir : Va_hir.Hir.module_ option;
      (* Lowered HIR when typechecking succeeded and a later stage
         failed, so editor type display still works. *)
  diags : Diagnostic.t list;
  wrap : bool;
      (* True when [diags] are in the dependency's coordinates and the
         consumer should report one edge diagnostic embedding the
         first of them. False when the message already describes the
         import itself (unknown, ambiguous, cycle, unreadable). *)
  tainted : bool;
      (* Outcome depended on the import stack (a cycle), so it must
         not be memoized: reached through another path the same
         module may load cleanly. *)
}

type outcome =
  | Loaded of loaded * string (* subtree fingerprint *)
  | Compiler_backed
  | Broken of broken

type resolution =
  | Resolved of string * string (* path, canonical *)
  | Backed
  | Failed of broken

type context = {
  target : Target.t;
  roots : string list;
  buffers : (string * string) list; (* normalized path -> text *)
  cache : cache;
  memo : (string, outcome) Hashtbl.t;
  (* Per-analysis memos. Resolution probes the filesystem and parses
     the importing package's manifest for every import edge, and a
     diamond-shaped graph reaches the same edge, file, and package
     identity many times in one analysis; that probing, not
     lowering, was most of the edit-to-diagnostics latency on a file
     importing the standard library. The memos live for one analysis
     only, so resolution itself is still never cached across
     requests: files created, deleted, or repointed between calls
     are picked up exactly as before. *)
  resolve_memo : (string * string, resolution) Hashtbl.t;
  read_memo : (string, (string, unit) result) Hashtbl.t;
  canonical_memo : (string, string) Hashtbl.t;
  identity_memo : (string, string) Hashtbl.t;
  dep_paths : string list ref;
  include_tests : bool;
      (* Typecheck [test]/[bench] bodies in the root document.
         [va check] prunes them, but the editor must not: a broken
         test body is exactly what the author is looking at, and
         [va test] would reject it, so diagnostics, hover, and
         inlay hints all include them. Dependencies keep [va check]
         semantics; only the root document's tests are checked. *)
}

let normalize_path path =
  let absolute =
    if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path
    else path
  in
  let parts =
    List.fold_left
      (fun acc part ->
        match part with
        | "" | "." -> acc
        | ".." -> ( match acc with _ :: rest -> rest | [] -> [])
        | part -> part :: acc)
      []
      (String.split_on_char '/' absolute)
  in
  "/" ^ String.concat "/" (List.rev parts)

let canonical_of_path path =
  match Driver_modules.stdlib_entry_identity_of_path path with
  | Some identity -> identity
  | None -> (
      try Unix.realpath path with Unix.Unix_error _ -> normalize_path path)

(* Release a closed document's own lowered modules. Dependency
   entries stay: the next document importing the standard library
   reuses them, which is the whole point of the cache. Keys are
   [canonical ^ "\x00" ^ fingerprint], so the document's entries are
   exactly those under its canonical prefix. *)
let forget_document cache ~uri =
  let path = Driver_lsp_decls.path_of_uri uri in
  let canonical = canonical_of_path path in
  Driver_lsp_cache.remove_where cache.table (fun key ->
      String.starts_with ~prefix:(canonical ^ "\x00") key)

let parse_import_error msg =
  (* Driver_modules.import_error returns a formatted
     [error[E0202]: ...] string; recover code and message. *)
  let prefix = "error[" in
  if String.starts_with ~prefix msg then
    match String.index_opt msg ']' with
    | Some close when close + 2 < String.length msg ->
        let code = String.sub msg 6 (close - 6) in
        let rest = String.sub msg (close + 2) (String.length msg - close - 2) in
        (code, String.trim rest)
    | _ -> ("E0202", msg)
  else ("E0202", msg)

let first_error diags =
  match
    List.find_opt
      (fun (d : Diagnostic.t) -> d.severity = Diagnostic.Error)
      diags
  with
  | Some d -> Some d
  | None -> ( match diags with d :: _ -> Some d | [] -> None)

let read_source ctx path =
  match Hashtbl.find_opt ctx.read_memo path with
  | Some result -> result
  | None ->
      let result =
        match List.assoc_opt (normalize_path path) ctx.buffers with
        | Some text -> Ok text
        | None -> (
            try Ok (In_channel.with_open_bin path In_channel.input_all)
            with Sys_error _ -> Error ())
      in
      Hashtbl.replace ctx.read_memo path result;
      result

let canonical_memoized ctx path =
  match Hashtbl.find_opt ctx.canonical_memo path with
  | Some canonical -> canonical
  | None ->
      let canonical = canonical_of_path path in
      Hashtbl.replace ctx.canonical_memo path canonical;
      canonical

let package_identity_memoized ctx file =
  match Hashtbl.find_opt ctx.identity_memo file with
  | Some identity -> identity
  | None ->
      let identity = Driver_modules.package_identity file in
      Hashtbl.replace ctx.identity_memo file identity;
      identity

(* An import of a file that exists only as an unsaved open buffer:
   filesystem resolution cannot see it yet, so check the candidate
   spellings [Driver_modules] resolution would probe against the
   buffer map before giving up. *)
let buffer_candidate ctx ~from_file literal =
  List.find_opt
    (fun path -> List.mem_assoc (normalize_path path) ctx.buffers)
    (Driver_modules.import_candidates ~from_file literal)

let resolve_literal_uncached ctx ~from_file written =
  (* [alias] shorthand expands exactly as in [Driver.load_hir]:
     the importing file's own va.toml is consulted, a sanctioned
     expansion may cross a package boundary, and a missing alias
     target reports the alias declaration, not an unknown import.
     Skipping expansion here is what made the editor reject
     @import("helper") that va check was asked to resolve. *)
  match Driver_modules.expand_alias ~from_file written with
  | Error msg ->
      let code, message = parse_import_error msg in
      Failed
        {
          hir = None;
          diags = [ Diagnostic.error ~code message ];
          wrap = false;
          tainted = false;
        }
  | Ok (literal, alias_sanctioned) -> (
      if
        (* builtin is compiler-generated; there is no stdlib module to
         typecheck, and a stray builtin folder must not shadow it. *)
        literal = "builtin"
      then Backed
      else
        match
          Driver_modules.import_error ~target:ctx.target ~alias_sanctioned
            ~from_file literal
        with
        | Some msg ->
            let code, message = parse_import_error msg in
            Failed
              {
                hir = None;
                diags = [ Diagnostic.error ~code message ];
                wrap = false;
                tainted = false;
              }
        | None -> (
            let relative =
              Driver_modules.resolve_import_path ~alias_sanctioned ~from_file
                literal
            in
            let manifest =
              match relative with
              | Some _ -> None
              | None ->
                  Driver_modules.resolve_manifest_import ~target:ctx.target
                    ~from_file literal
            in
            match (relative, manifest) with
            | Some path, _ | None, Some path ->
                Resolved (path, canonical_memoized ctx path)
            | None, None -> (
                (* Standard library source: the compiler's own search
                   first, then the workspace roots the editor gave
                   us, so diagnostics agree with ctrl-click about
                   where the package lives. The canonical identity
                   is the package name, matching
                   [Driver.canonical_path]; a realpath identity
                   would make nominal types mismatch every other
                   reference. *)
                match
                  Driver_lsp_resolve.find_stdlib_package ~roots:ctx.roots
                    ~from_file literal
                with
                | Some path -> Resolved (path, literal)
                | None -> (
                    match buffer_candidate ctx ~from_file literal with
                    | Some path -> Resolved (path, canonical_memoized ctx path)
                    | None ->
                        if List.mem literal Driver_modules.stdlib_names then
                          Backed
                        else
                          Failed
                            {
                              hir = None;
                              diags =
                                [
                                  Diagnostic.error ~code:"E0202"
                                    (Printf.sprintf
                                       "unknown import \"%s\"%s from %s: no \
                                        such file, manifest dependency, \
                                        [alias] target, or stdlib package. \
                                        Check the path, or declare it in \
                                        va.toml"
                                       written
                                       (if literal = written then ""
                                        else
                                          Printf.sprintf " (alias for \"%s\")"
                                            literal)
                                       from_file);
                                ];
                              wrap = false;
                              tainted = false;
                            }))))

let resolve_literal ctx ~from_file written =
  let key = (from_file, written) in
  match Hashtbl.find_opt ctx.resolve_memo key with
  | Some resolution -> resolution
  | None ->
      let resolution = resolve_literal_uncached ctx ~from_file written in
      Hashtbl.replace ctx.resolve_memo key resolution;
      resolution

let max_depth = 256

let rec load_module ctx ~stack ~depth ~file ~canonical source =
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
    match Hashtbl.find_opt ctx.memo canonical with
    | Some outcome -> outcome
    | None ->
        let outcome =
          load_module_uncached ctx ~stack:(canonical :: stack) ~depth ~file
            ~canonical source
        in
        (match outcome with
        | Broken { tainted = true; _ } -> ()
        | _ -> Hashtbl.replace ctx.memo canonical outcome);
        outcome

and load_module_uncached ctx ~stack ~depth ~file ~canonical source =
  let facts = Driver_lsp_facts.of_source ctx.cache.facts ctx.target source in
  let literals = facts.literals in
  let bindings = facts.bindings in
  let anchor_of literal =
    match List.find_opt (fun (_, lit, _) -> lit = literal) bindings with
    | Some (_, _, span) -> span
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
                  load_module ctx ~stack ~depth:(depth + 1) ~file:path
                    ~canonical:dep_canonical dep_source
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
    let direct = List.rev direct in
    let flat =
      Driver_lsp_diag_util.dedupe_entries
        (fun entry -> (entry.literal, entry.canonical))
        (List.concat (List.rev flat_parts))
    in
    let fingerprint =
      Digest.to_hex
        (Digest.string
           (canonical ^ "\x00" ^ source ^ "\x00"
           ^ String.concat "\x00" (List.rev fingerprints)))
    in
    let cache_key =
      canonical ^ "\x00" ^ fingerprint
      ^ (if depth = 0 then "\x00root" else "")
      ^ if depth = 0 && ctx.include_tests then "\x00tests" else ""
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
                ~imports facts.parsed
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
                    let unused =
                      if depth = 0 then
                        Driver_unused.unused_warnings_of_file facts.parsed
                      else []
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
  let ctx =
    {
      target;
      roots;
      buffers;
      cache;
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
  let outcome = load_module ctx ~stack:[] ~depth:0 ~file ~canonical text in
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
        Driver_lsp_diag_util.dedupe_diags
          (loaded.hir.Va_hir.Hir.mwarnings @ loaded.mir_warnings @ loaded.unused)
    | Compiler_backed -> []
    | Broken broken ->
        (* Root parse errors are independent of dependency health and
           stay visible; exact duplicates from a lowering failure are
           removed by [Driver_lsp_diag_util.dedupe_diags]. *)
        let parse_diags =
          (Driver_lsp_facts.of_source cache.facts target text).parse_diags
        in
        Driver_lsp_diag_util.dedupe_diags (parse_diags @ broken.diags)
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
