open Driver_lsp_json
open Driver_lsp_decls
open Driver_lsp_resolve

(* Where a new import binding goes: on its own line after the last
   existing import, else at the top of the file. The edit is a pure
   insertion at a line start. *)
let import_insertion text alias literal =
  let lines = String.split_on_char '\n' text in
  let last_import =
    lines
    |> List.mapi (fun index line -> (index, line))
    |> List.filter (fun (_, line) ->
        let trimmed = String.trim line in
        String.starts_with ~prefix:"const " trimmed
        && String.contains trimmed '@'
        &&
        let needle = "@import(" in
        let rec contains i =
          i + String.length needle <= String.length trimmed
          && (String.sub trimmed i (String.length needle) = needle
             || contains (i + 1))
        in
        contains 0)
    |> List.rev
    |> function
    | (index, _) :: _ -> Some (index + 1)
    | [] -> None
  in
  let line = Option.value last_import ~default:0 in
  let binding = "const " ^ alias ^ " = @import(\"" ^ literal ^ "\")\n" in
  (line, binding)

let import_edit text alias literal =
  let line, binding = import_insertion text alias literal in
  JObj
    [
      ( "range",
        JObj
          [
            ( "start",
              JObj
                [ ("line", JNum (float_of_int line)); ("character", JNum 0.0) ]
            );
            ( "end",
              JObj
                [ ("line", JNum (float_of_int line)); ("character", JNum 0.0) ]
            );
          ] );
      ("newText", JStr binding);
    ]

let sanitize_alias name =
  let mapped =
    String.map (fun c -> if Driver_lsp_pos.is_word_char c then c else '_') name
  in
  if mapped = "" || (mapped.[0] >= '0' && mapped.[0] <= '9') then
    "mod_" ^ mapped
  else mapped

(* Workspace modules the document could import: sibling files and
   subdirectories that resolve as a module import, the same set
   import-path completion offers, plus files under the workspace
   roots in the document's own directory tree. Whether a directory
   is an importable module is [Driver_modules] resolution, not a
   local entry-file probe. The literal is relative to the document,
   as VA imports are. *)
let workspace_modules ~uri =
  let dir = Filename.dirname (path_of_uri uri) in
  let current = Filename.basename (path_of_uri uri) in
  let rec walk depth dir prefix =
    if depth > 3 then []
    else
      try
        Sys.readdir dir |> Array.to_list
        |> List.concat_map (fun entry ->
            if
              String.starts_with ~prefix:"." entry
              || entry = "_build" || entry = "node_modules"
            then []
            else
              let path = Filename.concat dir entry in
              if
                Filename.check_suffix entry ".va" && not (Sys.is_directory path)
              then
                if prefix = "" && entry = current then []
                else
                  [
                    ( "./" ^ prefix ^ Filename.chop_suffix entry ".va",
                      Filename.chop_suffix entry ".va" );
                  ]
              else if Sys.is_directory path then
                if
                  Driver_modules.resolve_import_path
                    ~from_file:(path_of_uri uri)
                    ("./" ^ prefix ^ entry)
                  <> None
                then [ ("./" ^ prefix ^ entry, entry) ]
                else walk (depth + 1) path (prefix ^ entry ^ "/")
              else [])
      with Sys_error _ -> []
  in
  walk 0 dir ""

let items ~roots ~documents ~uri target text =
  let bindings = import_bindings target text in
  let imported_literals = List.map (fun (_, literal, _) -> literal) bindings in
  let taken =
    List.map (fun decl -> decl.dname) (declarations ~uri target text)
    @ List.map (fun decl -> decl.dname) (locals ~uri target text)
  in
  let alias_for base =
    let base = sanitize_alias base in
    if List.mem base taken then base ^ "_pkg" else base
  in
  let module_items literal base =
    let members = members_of_literal ~roots ~documents ~uri target literal in
    match
      List.find_opt (fun (_, imported, _) -> imported = literal) bindings
    with
    | Some (alias, _, _) ->
        (* Already imported, perhaps under another name: offer the
           qualified form under the alias in scope, with no edit. *)
        List.map
          (fun decl ->
            Driver_lsp_item.decl_item decl
              ~label:(alias ^ "." ^ decl.dname)
              ~insert:(alias ^ "." ^ decl.dname)
              ~filter:decl.dname
              ~detail:(decl.ddetail ^ "  (" ^ literal ^ ")")
              ~sort:("y" ^ decl.dname))
          members
    | None ->
        let alias = alias_for base in
        let edit = import_edit text alias literal in
        List.map
          (fun decl ->
            Driver_lsp_item.decl_item decl ~label:decl.dname
              ~insert:(alias ^ "." ^ decl.dname)
              ~detail:(decl.ddetail ^ "  (import " ^ literal ^ ")")
              ~sort:("z" ^ decl.dname) ~edits:[ edit ])
          members
  in
  let stdlib =
    Driver_modules.stdlib_names
    |> List.concat_map (fun literal -> module_items literal literal)
  in
  let workspace =
    workspace_modules ~uri
    |> List.filter (fun (literal, _) ->
        (not (List.mem literal imported_literals))
        || List.exists (fun (_, imported, _) -> imported = literal) bindings)
    |> List.concat_map (fun (literal, base) -> module_items literal base)
  in
  stdlib @ workspace

type candidate = {
  cmember : string;
  cqualified : string;
  cliteral : string;
  calias : string;
  cimport : (int * string) option;
      (** (line, binding text) to insert, [None] when the module is already
          imported under [calias]. *)
}

(* Exact-name auto-import candidates for the missing-import quick fix:
   the same modules and alias rules as completion, narrowed to one
   member name. *)
let candidates_for_name ~roots ~documents ~uri target text name =
  let bindings = import_bindings target text in
  let taken =
    List.map (fun decl -> decl.dname) (declarations ~uri target text)
    @ List.map (fun decl -> decl.dname) (locals ~uri target text)
  in
  let alias_for base =
    let base = sanitize_alias base in
    if List.mem base taken then base ^ "_pkg" else base
  in
  let from_module literal base =
    let members =
      members_of_literal ~roots ~documents ~uri target literal
      |> List.filter (fun decl -> decl.dname = name)
    in
    match members with
    | [] -> []
    | _ :: _ -> (
        match
          List.find_opt (fun (_, imported, _) -> imported = literal) bindings
        with
        | Some (alias, _, _) ->
            [
              {
                cmember = name;
                cqualified = alias ^ "." ^ name;
                cliteral = literal;
                calias = alias;
                cimport = None;
              };
            ]
        | None ->
            let alias = alias_for base in
            [
              {
                cmember = name;
                cqualified = alias ^ "." ^ name;
                cliteral = literal;
                calias = alias;
                cimport = Some (import_insertion text alias literal);
              };
            ])
  in
  let stdlib =
    Driver_modules.stdlib_names
    |> List.concat_map (fun literal -> from_module literal literal)
  in
  let workspace =
    workspace_modules ~uri
    |> List.concat_map (fun (literal, base) -> from_module literal base)
  in
  stdlib @ workspace
  |> List.sort_uniq (fun a b ->
      compare (a.cqualified, a.cliteral) (b.cqualified, b.cliteral))
