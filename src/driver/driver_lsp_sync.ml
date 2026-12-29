open Driver_lsp_json

let position_offset text pos =
  let line = Option.value (Option.bind (field "line" pos) as_int) ~default:0 in
  let character =
    Option.value (Option.bind (field "character" pos) as_int) ~default:0
  in
  Driver_lsp_pos.offset_of_position text line character

let apply_one text change =
  match Option.bind (field "text" change) as_string with
  | None -> None
  | Some replacement -> (
      match field "range" change with
      | None -> Some replacement
      | Some range ->
          let start =
            position_offset text
              (Option.value (field "start" range) ~default:JNull)
          in
          let stop =
            position_offset text
              (Option.value (field "end" range) ~default:JNull)
          in
          let stop = max start stop in
          Some
            (String.sub text 0 start ^ replacement
            ^ String.sub text stop (String.length text - stop)))

let apply_changes text changes =
  match changes with
  | JArr changes ->
      List.fold_left
        (fun acc change -> Option.bind acc (fun text -> apply_one text change))
        (Some text) changes
  | _ -> None

let uri_of_params params =
  let td = Option.value (field "textDocument" params) ~default:JNull in
  Option.value (Option.bind (field "uri" td) as_string) ~default:""

let record_version versions uri params =
  let td = Option.value (field "textDocument" params) ~default:JNull in
  match Option.bind (field "version" td) as_int with
  | Some version ->
      versions := (uri, version) :: List.remove_assoc uri !versions;
      Some version
  | None -> None

let did_open ~documents ~versions params =
  let td = Option.value (field "textDocument" params) ~default:JNull in
  let uri = uri_of_params params in
  let text =
    Option.value (Option.bind (field "text" td) as_string) ~default:""
  in
  ignore (record_version versions uri params);
  documents := (uri, text) :: List.remove_assoc uri !documents;
  Some (uri, text)

let did_change ~documents ~versions params =
  let td = Option.value (field "textDocument" params) ~default:JNull in
  let uri = uri_of_params params in
  let version = Option.bind (field "version" td) as_int in
  let stale =
    match (version, List.assoc_opt uri !versions) with
    | Some version, Some stored -> version < stored
    | _ -> false
  in
  if stale then None
  else (
    ignore (record_version versions uri params);
    let current = Option.value (List.assoc_opt uri !documents) ~default:"" in
    (* A change carrying no text at all keeps the old buffer rather
       than blanking the document. *)
    let text =
      match field "contentChanges" params with
      | Some changes -> (
          match apply_changes current changes with
          | Some text -> text
          | None -> current)
      | None -> current
    in
    documents := (uri, text) :: List.remove_assoc uri !documents;
    Some (uri, text))
