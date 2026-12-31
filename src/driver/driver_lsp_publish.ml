open Va_base
open Driver_lsp_json

type t = {
  cache : Driver_lsp_diag.cache;
  dep_map : (string * string list) list ref;
  last_compact_heap : int ref;
}

let create () =
  {
    cache = Driver_lsp_diag.create_cache ();
    dep_map = ref [];
    last_compact_heap = ref 0;
  }

let cache t = t.cache

let publish_one t ~send ~roots ~documents ~versions ~target ~uri text =
  (* Stamp the document version the diagnostics were computed from,
     so a client can drop a publish that a newer edit has already
     superseded instead of clearing fresh squiggles with stale ones. *)
  let version_field =
    match List.assoc_opt uri versions with
    | Some version -> [ ("version", JNum (float_of_int version)) ]
    | None -> []
  in
  match Driver_lsp_route.kind_of_uri uri with
  | Driver_lsp_route.Foreign ->
      (* Not ours: clear any stale diagnostics, publish none. *)
      send (Driver_lsp_route.empty_diagnostics uri)
  | Manifest ->
      send
        (JObj
           [
             ("jsonrpc", JStr "2.0");
             ("method", JStr "textDocument/publishDiagnostics");
             ( "params",
               JObj
                 ([
                    ("uri", JStr uri);
                    ("diagnostics", JArr (Driver_lsp_manifest.diagnostics text));
                  ]
                 @ version_field) );
           ])
  | Va ->
      let found, dep_paths =
        Driver_lsp_diag.diagnostics_of ~cache:t.cache ~roots ~documents ~uri
          target text
      in
      (* Dependency edges only grow. When an import breaks because its
     file was deleted, that publish reports no path for it, and
     dropping the edge would mean recreating the file never
     republishes the importer. A stale edge costs one extra
     republish; a lost edge costs a stuck diagnostic. *)
      let previous =
        Option.value (List.assoc_opt uri !(t.dep_map)) ~default:[]
      in
      let dep_paths = List.sort_uniq String.compare (previous @ dep_paths) in
      t.dep_map := (uri, dep_paths) :: List.remove_assoc uri !(t.dep_map);
      let diags =
        List.map
          (fun (d : Diagnostic.t) ->
            JObj
              ([
                 ( "range",
                   Driver_lsp_pos.range_json text d.span.Span.start_off
                     d.span.Span.end_off );
                 ( "severity",
                   JNum
                     (match d.severity with
                     | Diagnostic.Error -> 1.0
                     | Diagnostic.Warning -> 2.0
                     | Diagnostic.Note -> 3.0
                     | Diagnostic.Help -> 4.0) );
                 ("code", JStr d.code);
                 ("source", JStr "va");
                 ("message", JStr d.message);
               ]
              (* Dead code greys out and deprecated code strikes
                 through in the editor; the diverging statement rides
                 along as related information when the compiler named
                 one. *)
              @ (match Driver_lsp_diag_util.tags_of_code d.code with
                | [] -> []
                | tags ->
                    [
                      ( "tags",
                        JArr
                          (List.map (fun tag -> JNum (float_of_int tag)) tags)
                      );
                    ])
              @
              match d.secondary with
              | [] -> []
              | secondary ->
                  [
                    ( "relatedInformation",
                      JArr
                        (List.map
                           (fun (span, label) ->
                             JObj
                               [
                                 ( "location",
                                   JObj
                                     [
                                       ("uri", JStr uri);
                                       ( "range",
                                         Driver_lsp_pos.range_json text
                                           span.Span.start_off span.Span.end_off
                                       );
                                     ] );
                                 ("message", JStr label);
                               ])
                           secondary) );
                  ]))
          found
      in
      send
        (JObj
           [
             ("jsonrpc", JStr "2.0");
             ("method", JStr "textDocument/publishDiagnostics");
             ( "params",
               JObj
                 ([ ("uri", JStr uri); ("diagnostics", JArr diags) ]
                 @ version_field) );
           ])

let dependents t ~send ~roots ~documents ~versions ~target ~changed_uri =
  let changed_path =
    Driver_lsp_diag.normalize_path (Driver_lsp_decls.path_of_uri changed_uri)
  in
  (* A va.toml buffer edit can re-level lint diagnostics in every
     open file of the package, not only importers: republish all.
     The lint config fingerprint in the analysis cache key keeps
     the republish from serving stale levels. *)
  if Filename.basename changed_path = "va.toml" then
    List.iter
      (fun (uri, text) ->
        if uri <> changed_uri then
          publish_one t ~send ~roots ~documents ~versions ~target ~uri text)
      documents
  else
    List.iter
      (fun (uri, text) ->
        if uri <> changed_uri then
          match List.assoc_opt uri !(t.dep_map) with
          | Some dep_paths when List.mem changed_path dep_paths ->
              publish_one t ~send ~roots ~documents ~versions ~target ~uri text
          | _ -> ())
      documents

let publish t ~send ~roots ~documents ~versions ~target ~uri text =
  publish_one t ~send ~roots ~documents ~versions ~target ~uri text;
  dependents t ~send ~roots ~documents ~versions ~target ~changed_uri:uri

(* Every open document, for changes that can affect resolution
   everywhere at once: a manifest or lockfile edit on disk. The
   lowered-module cache is keyed by content fingerprint, so stale
   entries miss on their own and need no explicit invalidation. *)
let republish_all t ~send ~roots ~documents ~versions ~target =
  List.iter
    (fun (uri, text) ->
      publish_one t ~send ~roots ~documents ~versions ~target ~uri text)
    documents

let forget t ~uri =
  t.dep_map := List.remove_assoc uri !(t.dep_map);
  Driver_lsp_diag.forget_document t.cache ~uri;
  Driver_lsp_decls.forget_uri uri;
  (* Closing documents frees analysis the caches no longer hold,
     but the OCaml heap keeps the pages. Compact only once the heap
     is large and has grown well past the last compaction, so
     closing files in a small session never pays for it, closing
     many files at once does not compact per file, and a large
     session returns memory instead of holding the high-water mark. *)
  let heap_words = (Gc.stat ()).Gc.heap_words in
  if heap_words > 8_000_000 && heap_words > !(t.last_compact_heap) * 5 / 4 then (
    Gc.compact ();
    t.last_compact_heap := (Gc.stat ()).Gc.heap_words)

(* Files changed on disk outside the editor: a dependency edited in
   another tool, a manifest change, a deleted or newly created
   module. Open buffers win over disk, so an open document is left
   to the client's own sync; every open dependent of a changed file
   republishes, and a manifest or lockfile change republishes
   everything, since resolution itself may have moved. Returns
   whether anything relevant changed, so the caller can ask the
   client to refresh highlights, hints, and lenses. *)
let watched t ~send ~roots ~documents ~versions ~target changes =
  let manifest_changed = ref false in
  let relevant = ref false in
  List.iter
    (fun change ->
      let uri =
        Option.value (Option.bind (field "uri" change) as_string) ~default:""
      in
      let path = Driver_lsp_pos.path_of_uri uri in
      let base = Filename.basename path in
      if base = "va.toml" || base = "va.lock" then (
        manifest_changed := true;
        relevant := true)
      else if String.ends_with ~suffix:".va" path then (
        relevant := true;
        if not (List.mem_assoc uri documents) then
          dependents t ~send ~roots ~documents ~versions ~target
            ~changed_uri:uri))
    changes;
  if !manifest_changed then
    republish_all t ~send ~roots ~documents ~versions ~target;
  !relevant
