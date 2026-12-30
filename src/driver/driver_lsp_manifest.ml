open Driver_lsp_json
module Schema = Driver_manifest_schema
module Parse = Driver_lsp_manifest_parse

let range text (a, b) = Driver_lsp_pos.range_json text a b

let diag text span severity message =
  JObj
    [
      ("range", range text span);
      ("severity", JNum (float_of_int severity));
      ("source", JStr "va");
      ("message", JStr message);
    ]

(* Strip the error[E0202]: / warning[W0202]: prefix; the code
   travels in its own field, wording stays the resolver's. *)
let split_code message =
  let parse kind =
    let prefix = kind ^ "[" in
    if String.starts_with ~prefix message then
      match String.index_opt message ']' with
      | Some close
        when close + 2 < String.length message
             && String.sub message (close + 1) 2 = ": " ->
          Some
            ( String.sub message (String.length prefix)
                (close - String.length prefix),
              String.sub message (close + 3) (String.length message - close - 3)
            )
      | _ -> None
    else None
  in
  match parse "error" with Some _ as r -> r | None -> parse "warning"

let backquoted message =
  match String.index_opt message '`' with
  | None -> None
  | Some i -> (
      match String.index_from_opt message (i + 1) '`' with
      | Some j -> Some (String.sub message (i + 1) (j - i - 1))
      | None -> None)

let bracketed message =
  match String.index_opt message '[' with
  | None -> None
  | Some i -> (
      match String.index_from_opt message (i + 1) ']' with
      | Some j -> Some (String.sub message (i + 1) (j - i - 1))
      | None -> None)

let span_for_message doc text message =
  let first_line = (0, min (String.length text) 1) in
  let section_span name =
    List.find_opt
      (fun s -> String.concat "." s.Parse.spath = name)
      doc.Parse.sections
    |> Option.map (fun s -> s.Parse.sname_span)
  in
  let key_span ?section name =
    List.find_opt
      (fun e ->
        List.mem name e.Parse.ekey
        &&
        match section with
        | None -> true
        | Some sec -> String.concat "." e.Parse.esection = sec)
      doc.Parse.entries
    |> Option.map (fun e -> e.Parse.ekey_span)
  in
  match (bracketed message, backquoted message) with
  | Some sec, Some name -> (
      match key_span ~section:sec name with
      | Some span -> span
      | None -> (
          match section_span sec with
          | Some span -> span
          | None -> Option.value (key_span name) ~default:first_line))
  | Some sec, None -> Option.value (section_span sec) ~default:first_line
  | None, Some name -> Option.value (key_span name) ~default:first_line
  | None, None -> first_line

let diagnostics text =
  let doc = Parse.scan text in
  match Driver_toml.loads text with
  | Error e ->
      let pos = min e.Driver_toml.pos (String.length text) in
      [
        diag text
          (pos, min (String.length text) (pos + 1))
          1
          ("invalid va.toml: " ^ Driver_toml.format_error e);
      ]
  | Ok _ ->
      let manifest, errors = Driver_package.parse_manifest_text text in
      let make severity message =
        let code, body =
          match split_code message with
          | Some (code, body) -> (Some code, body)
          | None -> (None, message)
        in
        let fields =
          [
            ("range", range text (span_for_message doc text body));
            ("severity", JNum (float_of_int severity));
            ("source", JStr "va");
            ("message", JStr body);
          ]
        in
        JObj
          (match code with
          | Some code -> ("code", JStr code) :: fields
          | None -> fields)
      in
      List.map (make 1) errors
      @ List.map (make 2) manifest.Driver_package.mwarnings

let item ?detail ?documentation ?insert ?kind label =
  JObj
    ([
       ("label", JStr label);
       ("kind", JNum (float_of_int (Option.value kind ~default:10)));
     ]
    @ (match detail with Some d -> [ ("detail", JStr d) ] | None -> [])
    @ (match documentation with
      | Some d ->
          [
            ( "documentation",
              JObj [ ("kind", JStr "markdown"); ("value", JStr d) ] );
          ]
      | None -> [])
    @
    match insert with
    | Some text -> [ ("insertText", JStr text); ("insertTextFormat", JNum 2.0) ]
    | None -> [])

let snippet_for (k : Schema.key) =
  match k.Schema.kkind with
  | Schema.Enum _ | Schema.Target_triple | Schema.String | Schema.Path
  | Schema.Version | Schema.Version_req | Schema.Import_target ->
      k.Schema.kname ^ " = \"$1\""
  | Schema.String_array | Schema.Target_array -> k.Schema.kname ^ " = [\"$1\"]"
  | Schema.Table | Schema.Dependency -> k.Schema.kname ^ " = { $1 }"

(* Prose first, concrete example under it, in hover and completion
   documentation alike. *)
let doc_with_example doc example = doc ^ "\n\n```toml\n" ^ example ^ "\n```"

let key_item (k : Schema.key) =
  item
    ~detail:(Schema.kind_name k.Schema.kkind)
    ~documentation:(doc_with_example k.Schema.kdoc k.Schema.kexample)
    ~insert:(snippet_for k) k.Schema.kname

let section_item (s : Schema.section) =
  item ~kind:9 ~detail:"section"
    ~documentation:(doc_with_example s.Schema.sdoc s.Schema.sexample)
    ~insert:(s.Schema.sname ^ "]\n$0") s.Schema.sname

let target_triples =
  let archs = [ "x86_64"; "aarch64"; "wasm32" ] in
  let combos =
    [
      ("linux", [ "gnu"; "musl"; "none" ]);
      ("windows", [ "msvc"; "none" ]);
      ("macos", [ "none" ]);
      ("wasi", [ "none" ]);
      ("none", [ "none" ]);
    ]
  in
  List.concat_map
    (fun arch ->
      List.concat_map
        (fun (os, abis) ->
          List.map (fun abi -> arch ^ "-" ^ os ^ "-" ^ abi) abis)
        combos)
    archs

let manifest_dir uri = Filename.dirname (Driver_lsp_pos.path_of_uri uri)

let path_items uri typed =
  let dir = manifest_dir uri in
  let sub = Filename.dirname typed in
  let base = if sub = "." then dir else Filename.concat dir sub in
  match Sys.readdir base with
  | exception _ -> []
  | names ->
      Array.to_list names
      |> List.filter (fun name -> not (String.starts_with ~prefix:"." name))
      |> List.sort compare
      |> List.map (fun name ->
          let full = Filename.concat base name in
          let is_dir = try Sys.is_directory full with _ -> false in
          item
            ~kind:(if is_dir then 19 else 17)
            ~detail:(if is_dir then "folder" else "file")
            name)

let keys_for_section = function
  | [] -> Schema.root_keys
  | [ name ] -> (
      match Schema.find_section name with
      | Some s when s.Schema.sdynamic = None -> s.Schema.skeys
      | _ -> [])
  | _ -> []

let present_keys doc section =
  List.filter_map
    (fun e ->
      if e.Parse.esection = section then
        match e.Parse.ekey with [ k ] -> Some k | _ -> None
      else None)
    doc.Parse.entries

let typed_value text offset =
  let line_start, _ = Driver_lsp_pos.line_bounds text offset in
  let before = String.sub text line_start (offset - line_start) in
  match String.rindex_opt before '"' with
  | Some i -> String.sub before (i + 1) (String.length before - i - 1)
  | None -> ""

let value_items uri text offset entry section =
  let typed = typed_value text offset in
  let line_start, line_end = Driver_lsp_pos.line_bounds text offset in
  let line = String.sub text line_start (line_end - line_start) in
  let in_inline_table =
    match String.index_opt line '{' with
    | Some i -> line_start + i < offset
    | None -> false
  in
  match (section, entry) with
  | [ "dependencies" ], _ when in_inline_table ->
      List.map key_item Schema.dependency_keys
  | [ "target"; _; "dependencies" ], _ when in_inline_table ->
      List.map key_item Schema.dependency_keys
  | [ "alias" ], _ ->
      List.map
        (fun name -> item ~kind:9 ~detail:"standard library" name)
        Schema.stdlib_names
      @ path_items uri typed
  | [ "dependencies" ], _ ->
      [
        item ~detail:"path dependency" ~insert:"{ path = \"$1\" }"
          "{ path = ... }";
        item ~detail:"version requirement" ~insert:"\"^$1\"" "\"^...\"";
      ]
  | _, Some e -> (
      let keys = keys_for_section section in
      match e.Parse.ekey with
      | [ name ] -> (
          match List.find_opt (fun k -> k.Schema.kname = name) keys with
          | Some k -> (
              match k.Schema.kkind with
              | Schema.Enum values -> List.map (fun v -> item ~kind:20 v) values
              | Schema.Target_triple | Schema.Target_array ->
                  List.map (fun v -> item ~kind:20 v) target_triples
              | Schema.Path -> path_items uri typed
              | _ -> [])
          | None -> [])
      | _ -> [])
  | _ -> []

let completion ~uri text offset =
  let doc = Parse.scan text in
  match Parse.context_at text doc offset with
  | Parse.In_section_header _ ->
      List.map section_item
        (List.filter (fun s -> s.Schema.sdeprecated = None) Schema.sections)
      @ [
          item ~kind:9 ~detail:"target dependencies"
            ~insert:"target.'cfg(os = \"$1\")'.dependencies]\n$0"
            "target.'cfg(...)'.dependencies";
        ]
  | Parse.Key_position section ->
      let present = present_keys doc section in
      let keys =
        List.filter
          (fun k -> not (List.mem k.Schema.kname present))
          (keys_for_section section)
      in
      let key_items = List.map key_item keys in
      if section = [] then
        key_items
        @ List.map
            (fun s ->
              item ~kind:9 ~detail:"section"
                ~documentation:
                  (doc_with_example s.Schema.sdoc s.Schema.sexample)
                ~insert:("[" ^ s.Schema.sname ^ "]\n$0")
                ("[" ^ s.Schema.sname ^ "]"))
            (List.filter (fun s -> s.Schema.sdeprecated = None) Schema.sections)
      else key_items
  | Parse.Value_position (entry, section) ->
      value_items uri text offset entry section
  | Parse.Elsewhere _ -> []

let hover_text value =
  JObj
    [ ("contents", JObj [ ("kind", JStr "markdown"); ("value", JStr value) ]) ]

let key_hover (k : Schema.key) =
  doc_with_example k.Schema.kdoc k.Schema.kexample
  ^
  match k.Schema.kdeprecated with
  | Some note -> "\n\nDeprecated: " ^ note ^ "."
  | None -> ""

let hover ~uri:_ text offset =
  let doc = Parse.scan text in
  let section_hover =
    List.find_opt
      (fun s -> fst s.Parse.sspan <= offset && offset <= snd s.Parse.sspan)
      doc.Parse.sections
  in
  match section_hover with
  | Some s -> (
      match s.Parse.spath with
      | [ name ] -> (
          match Schema.find_section name with
          | Some sec ->
              hover_text (doc_with_example sec.Schema.sdoc sec.Schema.sexample)
          | None -> JNull)
      | _ -> JNull)
  | None -> (
      let entry =
        List.find_opt
          (fun e -> fst e.Parse.espan <= offset && offset <= snd e.Parse.espan)
          doc.Parse.entries
      in
      match entry with
      | None -> JNull
      | Some e -> (
          match (e.Parse.esection, e.Parse.ekey) with
          | [ "dependencies" ], [ name ] ->
              hover_text
                ("```toml\n" ^ name ^ " = ...\n```\n\nDependency on the " ^ name
               ^ " package. A path, version, git, or url source; standard \
                  library packages need no declaration.")
          | [ "alias" ], [ name ] ->
              let target = Option.value e.Parse.evalue ~default:"" in
              hover_text
                ("```toml\n" ^ name ^ " = \"" ^ target
               ^ "\"\n```\n\nImport alias: @import(\"" ^ name
               ^ "\") means @import(\"" ^ target ^ "\").")
          | section, [ name ] -> (
              match
                List.find_opt
                  (fun k -> k.Schema.kname = name)
                  (keys_for_section section)
              with
              | Some k -> hover_text (key_hover k)
              | None -> JNull)
          | _ -> JNull))

let document_symbols text =
  let doc = Parse.scan text in
  (* A nameless section ([]) or key ("" = 1) has no outline name;
     DocumentSymbol.name must be non-empty, and one falsy name makes
     VS Code reject every symbol in the file. Diagnostics already
     flag the invalid manifest, so the outline just skips them. *)
  let named path = path <> [] && List.for_all (fun part -> part <> "") path in
  let entry_symbol e =
    JObj
      [
        ("name", JStr (String.concat "." e.Parse.ekey));
        ("kind", JNum 13.0);
        ("range", range text e.Parse.espan);
        ("selectionRange", range text e.Parse.ekey_span);
      ]
  in
  let root_entries =
    List.filter
      (fun e -> e.Parse.esection = [] && named e.Parse.ekey)
      doc.Parse.entries
  in
  List.map entry_symbol root_entries
  @ List.map
      (fun s ->
        let children =
          List.filter
            (fun e -> e.Parse.esection = s.Parse.spath && named e.Parse.ekey)
            doc.entries
        in
        JObj
          [
            ("name", JStr (String.concat "." s.Parse.spath));
            ("kind", JNum 2.0);
            ("range", range text s.Parse.sspan);
            ("selectionRange", range text s.Parse.sname_span);
            ("children", JArr (List.map entry_symbol children));
          ])
      (List.filter (fun s -> named s.Parse.spath) doc.Parse.sections)

let location_of_path path =
  JObj
    [
      ("uri", JStr (Driver_lsp_pos.uri_of_path path));
      ( "range",
        JObj
          [
            ("start", JObj [ ("line", JNum 0.0); ("character", JNum 0.0) ]);
            ("end", JObj [ ("line", JNum 0.0); ("character", JNum 0.0) ]);
          ] );
    ]

let definition ~uri text offset =
  let doc = Parse.scan text in
  let dir = manifest_dir uri in
  let entry =
    List.find_opt
      (fun e -> fst e.Parse.espan <= offset && offset <= snd e.Parse.espan)
      doc.Parse.entries
  in
  match entry with
  | None -> JNull
  | Some e -> (
      let resolve rel =
        let full =
          if Filename.is_relative rel then Filename.concat dir rel else rel
        in
        let manifest = Filename.concat full "va.toml" in
        if Sys.file_exists manifest then Some manifest
        else if Sys.file_exists full then Some full
        else
          let index = Filename.concat full "index.va" in
          if Sys.file_exists index then Some index else None
      in
      let target =
        match (e.Parse.esection, e.Parse.ekey, e.Parse.evalue) with
        | [], [ ("entry" | "bin") ], Some rel -> resolve rel
        | [ "alias" ], [ _ ], Some rel -> resolve rel
        | [ "dependencies" ], [ _ ], Some rel -> resolve rel
        | [ "dependencies" ], [ _ ], None ->
            let stmt =
              String.sub text (fst e.Parse.espan)
                (snd e.Parse.espan - fst e.Parse.espan)
            in
            let rec find_path i =
              if i + 6 > String.length stmt then None
              else if String.sub stmt i 6 = "path =" then
                match String.index_from_opt stmt i '"' with
                | Some q -> (
                    match String.index_from_opt stmt (q + 1) '"' with
                    | Some q2 -> resolve (String.sub stmt (q + 1) (q2 - q - 1))
                    | None -> None)
                | None -> None
              else find_path (i + 1)
            in
            find_path 0
        | _ -> None
      in
      match target with Some path -> location_of_path path | None -> JNull)

let edit_action uri text title kind span new_text =
  JObj
    [
      ("title", JStr title);
      ("kind", JStr kind);
      ( "edit",
        JObj
          [
            ( "changes",
              JObj
                [
                  ( uri,
                    JArr
                      [
                        JObj
                          [
                            ("range", range text span);
                            ("newText", JStr new_text);
                          ];
                      ] );
                ] );
          ] );
    ]

let code_actions ~uri text (lo, hi) =
  let doc = Parse.scan text in
  let overlaps (a, b) = a <= hi && lo <= b in
  let actions = ref [] in
  List.iter
    (fun s ->
      if s.Parse.spath = [ "native" ] && overlaps s.Parse.sspan then
        actions :=
          edit_action uri text "Rename [native] to [link]" "quickfix"
            s.Parse.sname_span "link"
          :: !actions)
    doc.Parse.sections;
  List.iter
    (fun e ->
      if overlaps e.Parse.espan then (
        (match (e.Parse.esection, e.Parse.ekey) with
        | [ "package" ], [ "entry" ] ->
            let line =
              String.sub text (fst e.Parse.espan)
                (snd e.Parse.espan - fst e.Parse.espan)
            in
            actions :=
              edit_action uri text "Move entry to the root table" "quickfix"
                e.Parse.espan ""
              :: edit_action uri text
                   "Move entry to the root table (insert at top)" "quickfix"
                   (0, 0) (line ^ "\n")
              :: !actions
        | [ "alias" ], [ name ] when List.mem name Schema.stdlib_names ->
            actions :=
              edit_action uri text
                ("Rename alias " ^ name ^ " to " ^ name ^ "_alias")
                "quickfix" e.Parse.ekey_span (name ^ "_alias")
              :: !actions
        | section, [ name ] ->
            let known = keys_for_section section in
            if
              known <> []
              && (not (List.exists (fun k -> k.Schema.kname = name) known))
              && not (String.starts_with ~prefix:"x-" name)
            then (
              actions :=
                edit_action uri text
                  ("Remove unknown key " ^ name)
                  "quickfix" e.Parse.espan ""
                :: !actions;
              match
                Schema.suggest name (List.map (fun k -> k.Schema.kname) known)
              with
              | Some suggestion ->
                  actions :=
                    edit_action uri text
                      ("Rename " ^ name ^ " to " ^ suggestion)
                      "quickfix" e.Parse.ekey_span suggestion
                    :: !actions
              | None -> ())
        | _ -> ());
        ()))
    doc.Parse.entries;
  let has_root name =
    List.exists
      (fun e -> e.Parse.esection = [] && e.Parse.ekey = [ name ])
      doc.Parse.entries
  in
  if not (has_root "name") then
    actions :=
      edit_action uri text "Add package name and version" "quickfix" (0, 0)
        "name = \"app\"\nversion = \"0.1.0\"\n"
      :: !actions;
  List.rev !actions
