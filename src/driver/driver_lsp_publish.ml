open Va_base
open Driver_lsp_json

type t = {
  cache : Driver_lsp_diag.cache;
  dep_map : (string * string list) list ref;
}

let create () = { cache = Driver_lsp_diag.create_cache (); dep_map = ref [] }
let cache t = t.cache

let publish_one t ~send ~roots ~documents ~target ~uri text =
  let found, dep_paths =
    Driver_lsp_diag.diagnostics_of ~cache:t.cache ~roots ~documents ~uri target
      text
  in
  t.dep_map := (uri, dep_paths) :: List.remove_assoc uri !(t.dep_map);
  let diags =
    List.map
      (fun (d : Diagnostic.t) ->
        JObj
          [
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
          ])
      found
  in
  send
    (JObj
       [
         ("jsonrpc", JStr "2.0");
         ("method", JStr "textDocument/publishDiagnostics");
         ("params", JObj [ ("uri", JStr uri); ("diagnostics", JArr diags) ]);
       ])

let dependents t ~send ~roots ~documents ~target ~changed_uri =
  let changed_path =
    Driver_lsp_diag.normalize_path (Driver_lsp_decls.path_of_uri changed_uri)
  in
  List.iter
    (fun (uri, text) ->
      if uri <> changed_uri then
        match List.assoc_opt uri !(t.dep_map) with
        | Some dep_paths when List.mem changed_path dep_paths ->
            publish_one t ~send ~roots ~documents ~target ~uri text
        | _ -> ())
    documents

let publish t ~send ~roots ~documents ~target ~uri text =
  publish_one t ~send ~roots ~documents ~target ~uri text;
  dependents t ~send ~roots ~documents ~target ~changed_uri:uri
