open Va_base
open Driver_lsp_json
module Parse = Driver_lsp_manifest_parse

(* Rename for names that live in the manifest and the filesystem
   rather than in a declaration: [alias] keys, and module files.
   Everything here is spelling-preserving: an edit rewrites only the
   segment that named the old thing, in the style it was written. *)

type alias_target = {
  aname : string;
  akey_span : int * int;
  aplaceholder_span : int * int;
  amanifest_uri : string;
  amanifest_text : string;
}

type edit = { euri : string; etext : string; espan : int * int; enew : string }

let normalize = Driver_lsp_pos.normalize_path
let path_of_uri = Driver_lsp_pos.path_of_uri

let valid_new_name name =
  name <> "_"
  && Driver_lsp_action_edit.is_ident name
  && Va_syntax.Token.keyword_of_string name = None

let read_file path =
  try Some (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error _ -> None

let text_of_path ~documents path =
  let wanted = normalize path in
  match
    List.find_opt
      (fun (uri, _) -> normalize (path_of_uri uri) = wanted)
      documents
  with
  | Some (_, text) -> Some text
  | None -> read_file path

let head_of literal =
  match String.split_on_char '/' literal with
  | head :: _ -> head
  | [] -> literal

let alias_entries text =
  (Parse.scan text).Parse.entries
  |> List.filter_map (fun entry ->
      match (entry.Parse.esection, entry.Parse.ekey) with
      | [ "alias" ], [ name ] -> Some (name, entry)
      | _ -> None)

let alias_at ~documents ~target uri text offset =
  if Parse.is_manifest_uri uri then
    alias_entries text
    |> List.find_opt (fun (_, entry) ->
        let start, stop = entry.Parse.ekey_span in
        start <= offset && offset <= stop)
    |> Option.map (fun (name, entry) ->
        {
          aname = name;
          akey_span = entry.Parse.ekey_span;
          aplaceholder_span = entry.Parse.ekey_span;
          amanifest_uri = uri;
          amanifest_text = text;
        })
  else
    let file = path_of_uri uri in
    Driver_modules.imports_with_spans_of_source target text
    |> List.find_map (fun (literal, span) ->
        (* The span covers the quoted string; only its head segment
           names the alias, so only that segment starts a rename. *)
        let head = head_of literal in
        let head_start = span.Span.start_off + 1 in
        let head_stop = head_start + String.length head in
        if offset < head_start || offset > head_stop then None
        else
          match Driver_package.find_manifest_from (Filename.dirname file) with
          | None -> None
          | Some manifest_path -> (
              match text_of_path ~documents manifest_path with
              | None -> None
              | Some manifest_text ->
                  alias_entries manifest_text
                  |> List.find_opt (fun (name, _) -> name = head)
                  |> Option.map (fun (name, entry) ->
                      {
                        aname = name;
                        akey_span = entry.Parse.ekey_span;
                        aplaceholder_span = (head_start, head_stop);
                        amanifest_uri = Driver_lsp_pos.uri_of_path manifest_path;
                        amanifest_text = manifest_text;
                      })))

let workspace_edit edits =
  let edits =
    List.sort_uniq
      (fun a b -> compare (a.euri, a.espan, a.enew) (b.euri, b.espan, b.enew))
      edits
  in
  let by_uri =
    List.fold_left
      (fun acc edit ->
        let existing =
          Option.value (List.assoc_opt edit.euri acc) ~default:[]
        in
        (edit.euri, edit :: existing) :: List.remove_assoc edit.euri acc)
      [] edits
    |> List.sort (fun (a, _) (b, _) -> compare a b)
  in
  JObj
    [
      ( "changes",
        JObj
          (List.map
             (fun (uri, uri_edits) ->
               let index =
                 match uri_edits with
                 | edit :: _ -> Driver_lsp_pos.line_index_of_text edit.etext
                 | [] -> Driver_lsp_pos.line_index_of_text ""
               in
               ( uri,
                 JArr
                   (List.map
                      (fun edit ->
                        let start, stop = edit.espan in
                        JObj
                          [
                            ( "range",
                              Driver_lsp_pos.range_json_indexed index start stop
                            );
                            ("newText", JStr edit.enew);
                          ])
                      (List.rev uri_edits)) ))
             by_uri) );
    ]

let alias_edit ~roots ~documents ~target alias ~new_name =
  let manifest_path = path_of_uri alias.amanifest_uri in
  let entries = (Parse.scan alias.amanifest_text).Parse.entries in
  let declared =
    entries
    |> List.filter_map (fun entry ->
        match (entry.Parse.esection, entry.Parse.ekey) with
        | ([ "alias" ] | [ "dependencies" ]), [ name ] -> Some name
        | _ -> None)
  in
  if
    (not (valid_new_name new_name))
    || List.mem new_name Driver_modules.stdlib_names
    || (new_name <> alias.aname && List.mem new_name declared)
  then None
  else
    let key_edit =
      {
        euri = alias.amanifest_uri;
        etext = alias.amanifest_text;
        espan = alias.akey_span;
        enew = new_name;
      }
    in
    (* A chained alias target naming this alias as its head. *)
    let chain_edits =
      alias_entries alias.amanifest_text
      |> List.filter_map (fun (name, entry) ->
          match entry.Parse.evalue with
          | Some value when name <> alias.aname && head_of value = alias.aname
            ->
              let start = fst entry.Parse.evalue_span + 1 in
              Some
                {
                  euri = alias.amanifest_uri;
                  etext = alias.amanifest_text;
                  espan = (start, start + String.length alias.aname);
                  enew = new_name;
                }
          | _ -> None)
    in
    (* Import sites in the declaring package. A file whose nearest
       manifest is a different one reads the same spelling through
       its own [alias] table, so it is not a site. *)
    let site_edits =
      Driver_lsp_workspace.candidate_files ~roots ~documents
        ~defining_path:manifest_path ~cursor_path:manifest_path
      |> List.concat_map (fun (uri, text) ->
          let file = path_of_uri uri in
          match Driver_package.find_manifest_from (Filename.dirname file) with
          | Some nearest when normalize nearest = normalize manifest_path ->
              Driver_modules.imports_with_spans_of_source target text
              |> List.filter_map (fun (literal, span) ->
                  if head_of literal <> alias.aname then None
                  else
                    let start = span.Span.start_off + 1 in
                    Some
                      {
                        euri = uri;
                        etext = text;
                        espan = (start, start + String.length alias.aname);
                        enew = new_name;
                      })
          | _ -> [])
    in
    Some (workspace_edit (key_edit :: (chain_edits @ site_edits)))

(* The spelling of [new_path] as written from [from_dir], in the style
   of [old_literal]: a [.va] suffix stays, a folder spelling of an
   [index.va] stays a folder, and a leading [./] stays. *)
let respell ~from_dir ~old_path ~new_path old_literal =
  let strip_va path =
    if String.ends_with ~suffix:".va" path then
      String.sub path 0 (String.length path - 3)
    else path
  in
  let target =
    if
      Filename.basename old_path = "index.va"
      && Filename.basename new_path = "index.va"
      && Filename.basename old_literal <> "index"
      && Filename.basename old_literal <> "index.va"
    then Filename.dirname new_path
    else if String.ends_with ~suffix:".va" old_literal then new_path
    else strip_va new_path
  in
  let from_parts =
    String.split_on_char '/' (normalize from_dir)
    |> List.filter (fun part -> part <> "")
  in
  let to_parts =
    String.split_on_char '/' (normalize target)
    |> List.filter (fun part -> part <> "")
  in
  let rec common a b =
    match (a, b) with x :: xs, y :: ys when x = y -> 1 + common xs ys | _ -> 0
  in
  let shared = common from_parts to_parts in
  let ups = List.length from_parts - shared in
  let rest = List.filteri (fun i _ -> i >= shared) to_parts in
  let relative = String.concat "/" (List.init ups (fun _ -> "..") @ rest) in
  if String.starts_with ~prefix:"./" old_literal && ups = 0 then "./" ^ relative
  else if String.starts_with ~prefix:"../" old_literal && ups = 0 then
    "./" ^ relative
  else relative

let resolves_to ~base_dir literal old_path =
  let candidate =
    normalize
      (if Filename.is_relative literal then Filename.concat base_dir literal
       else literal)
  in
  List.mem (normalize old_path)
    [ candidate; candidate ^ ".va"; candidate ^ "/index.va" ]

let will_rename_one ~roots ~documents ~target old_path new_path =
  let candidates =
    Driver_lsp_workspace.candidate_files ~roots ~documents
      ~defining_path:old_path ~cursor_path:old_path
  in
  let import_edits =
    candidates
    |> List.concat_map (fun (uri, text) ->
        let file = path_of_uri uri in
        let deps, aliases =
          Driver_modules.manifest_import_names ~from_file:file
        in
        Driver_modules.imports_with_spans_of_source target text
        |> List.filter_map (fun (literal, span) ->
            let head = head_of literal in
            (* Through an alias, dependency, or stdlib name the
               literal still names the same module after the move;
               the declaration edit below is what changes. *)
            if
              List.mem head aliases || List.mem head deps
              || List.mem head Driver_modules.stdlib_names
            then None
            else
              match Driver_modules.expand_alias ~from_file:file literal with
              | Error _ -> None
              | Ok (expanded, sanctioned) -> (
                  match
                    Driver_modules.resolve_import_path
                      ~alias_sanctioned:sanctioned ~from_file:file expanded
                  with
                  | Some resolved when normalize resolved = normalize old_path
                    ->
                      let spelling =
                        respell ~from_dir:(Filename.dirname file) ~old_path
                          ~new_path literal
                      in
                      Some
                        {
                          euri = uri;
                          etext = text;
                          espan = (span.Span.start_off, span.Span.end_off);
                          enew = "\"" ^ spelling ^ "\"";
                        }
                  | _ -> None)))
  in
  let manifest_paths =
    let from_candidates =
      candidates
      |> List.filter_map (fun (uri, _) ->
          Driver_package.find_manifest_from (Filename.dirname (path_of_uri uri)))
    in
    let from_documents =
      documents
      |> List.filter_map (fun (uri, _) ->
          if Parse.is_manifest_uri uri then Some (path_of_uri uri) else None)
    in
    let own =
      Option.to_list
        (Driver_package.find_manifest_from (Filename.dirname old_path))
    in
    from_candidates @ from_documents @ own
    |> List.map normalize |> List.sort_uniq compare
  in
  let manifest_edits =
    manifest_paths
    |> List.concat_map (fun manifest_path ->
        match text_of_path ~documents manifest_path with
        | None -> []
        | Some text ->
            let manifest_dir = Filename.dirname manifest_path in
            let uri = Driver_lsp_pos.uri_of_path manifest_path in
            let aliases = List.map fst (alias_entries text) in
            (Parse.scan text).Parse.entries
            |> List.filter_map (fun entry ->
                match
                  (entry.Parse.esection, entry.Parse.ekey, entry.Parse.evalue)
                with
                | [ "alias" ], [ _ ], Some value
                  when (not (List.mem (head_of value) aliases))
                       && (not
                             (List.mem (head_of value)
                                Driver_modules.stdlib_names))
                       && resolves_to ~base_dir:manifest_dir value old_path ->
                    Some (entry, value)
                | [], ([ "entry" ] | [ "bin" ]), Some value
                  when resolves_to ~base_dir:manifest_dir value old_path ->
                    Some (entry, value)
                | [ "package" ], [ "entry" ], Some value
                  when resolves_to ~base_dir:manifest_dir value old_path ->
                    Some (entry, value)
                | _ -> None)
            |> List.map (fun (entry, value) ->
                let spelling =
                  respell ~from_dir:manifest_dir ~old_path ~new_path value
                in
                {
                  euri = uri;
                  etext = text;
                  espan = entry.Parse.evalue_span;
                  enew = "\"" ^ spelling ^ "\"";
                }))
  in
  import_edits @ manifest_edits

let will_rename_files ~roots ~documents ~target params =
  let files =
    match field "files" params with Some (JArr files) -> files | _ -> []
  in
  files
  |> List.concat_map (fun file ->
      let uri_of name =
        Option.value (Option.bind (field name file) as_string) ~default:""
      in
      let old_path = path_of_uri (uri_of "oldUri") in
      let new_path = path_of_uri (uri_of "newUri") in
      if
        String.ends_with ~suffix:".va" old_path
        && String.ends_with ~suffix:".va" new_path
        && normalize old_path <> normalize new_path
      then will_rename_one ~roots ~documents ~target old_path new_path
      else [])
  |> workspace_edit

(* Prepare/rename dispatch shared by manifest and VA documents: an
   [alias] target wins, then the declaration search for VA files. *)
let prepare ~roots ~documents ~target ~is_va uri text offset =
  match alias_at ~documents ~target uri text offset with
  | Some alias ->
      let start, stop = alias.aplaceholder_span in
      JObj
        [
          ("range", Driver_lsp_pos.range_json text start stop);
          ("placeholder", JStr alias.aname);
        ]
  | None -> (
      if not is_va then JNull
      else
        match
          Driver_lsp_refs.target_at ~roots ~documents ~target uri text offset
        with
        | Some info when Driver_lsp_refs.renameable info ->
            let start, stop = info.Driver_lsp_refs.word_span in
            JObj
              [
                ("range", Driver_lsp_pos.range_json text start stop);
                ("placeholder", JStr info.Driver_lsp_refs.word);
              ]
        | _ -> JNull)

let rename ~roots ~documents ~target ~is_va uri text offset ~new_name =
  if not (valid_new_name new_name) then JNull
  else
    match alias_at ~documents ~target uri text offset with
    | Some alias ->
        Option.value
          (alias_edit ~roots ~documents ~target alias ~new_name)
          ~default:JNull
    | None -> (
        if not is_va then JNull
        else
          match
            Driver_lsp_refs.target_at ~roots ~documents ~target uri text offset
          with
          | Some info when Driver_lsp_refs.renameable info ->
              Driver_lsp_refs.workspace_edit_json info ~new_name
                (Driver_lsp_refs.occurrences_of ~roots ~documents ~target uri
                   text info)
          | _ -> JNull)
