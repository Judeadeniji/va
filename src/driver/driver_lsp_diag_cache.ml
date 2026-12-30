open Va_base

(* Cross-call analysis cache for editor diagnostics, split out of
   [Driver_lsp_diag] so that module stays under the file cap. The
   loader there fills these tables; this module owns their shape,
   their bounds, and releasing a closed document's entries. *)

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
