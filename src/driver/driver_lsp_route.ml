type kind = Manifest | Va | Foreign

let kind_of_uri uri =
  let base = Filename.basename (Driver_lsp_pos.path_of_uri uri) in
  if base = "va.toml" then Manifest
  else if String.ends_with ~suffix:".toml" base then Foreign
  else Va

let classify ~language_id uri =
  match kind_of_uri uri with
  | (Manifest | Foreign) as kind -> kind
  | Va -> ( match language_id with None | Some "va" -> Va | Some _ -> Foreign)

let empty_diagnostics uri =
  let open Driver_lsp_json in
  JObj
    [
      ("jsonrpc", JStr "2.0");
      ("method", JStr "textDocument/publishDiagnostics");
      ("params", JObj [ ("uri", JStr uri); ("diagnostics", JArr []) ]);
    ]
