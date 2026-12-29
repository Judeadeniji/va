open Va_base
open Driver_lsp_json
open Driver_lsp_decls
open Driver_lsp_resolve

(* Language server: JSON-RPC over stdio, UTF-16 positions on the wire,
   UTF-8 byte offsets inside (Driver_lsp_pos). Analysis reuses the
   parser and HIR lowering, so editor diagnostics match the compiler. *)

let capabilities =
  JObj
    [
      ("positionEncoding", JStr "utf-16");
      ( "textDocumentSync",
        JObj
          [
            ("openClose", JBool true);
            ("change", JNum 1.0);
            ("save", JObj [ ("includeText", JBool false) ]);
          ] );
      ("documentFormattingProvider", JBool true);
      ("hoverProvider", JBool true);
      ("definitionProvider", JBool true);
      ("typeDefinitionProvider", JBool true);
      ("referencesProvider", JBool true);
      ("renameProvider", JObj [ ("prepareProvider", JBool true) ]);
      ( "completionProvider",
        JObj
          [
            ( "triggerCharacters",
              JArr
                [
                  JStr ".";
                  JStr "\"";
                  JStr "@";
                  JStr "#";
                  JStr "(";
                  JStr ",";
                  JStr "{";
                ] );
            ("resolveProvider", JBool true);
          ] );
      ( "signatureHelpProvider",
        JObj
          [
            ("triggerCharacters", JArr [ JStr "("; JStr "," ]);
            ("retriggerCharacters", JArr [ JStr "," ]);
          ] );
      ("documentSymbolProvider", JBool true);
      ("inlayHintProvider", JBool true);
      ("workspaceSymbolProvider", JBool true);
      ("documentHighlightProvider", JBool true);
      ("foldingRangeProvider", JBool true);
      ("selectionRangeProvider", JBool true);
      ( "semanticTokensProvider",
        JObj
          [
            ("legend", Driver_lsp_semantic.legend_json);
            ("full", JBool true);
            ("range", JBool false);
          ] );
      ( "codeActionProvider",
        JObj
          [
            ( "codeActionKinds",
              JArr
                [
                  JStr "quickfix";
                  JStr "refactor";
                  JStr "refactor.extract";
                  JStr "refactor.inline";
                  JStr "source.fixAll";
                  JStr "source.format";
                  JStr "source.organizeImports";
                ] );
            ("resolveProvider", JBool false);
          ] );
    ]

let run ~target ~format_source =
  let documents = ref [] in
  (* Workspace roots from initialize, for locating the standard
     library source tree. The editor's working directory and the
     binary's location do not reliably name it. *)
  let roots = ref [] in
  let publisher = Driver_lsp_publish.create () in
  let shutdown = ref false in
  let read_message () =
    let rec headers len =
      match In_channel.input_line stdin with
      | None -> None
      | Some line ->
          let line = String.trim line in
          if line = "" then len
          else if String.starts_with ~prefix:"Content-Length:" line then
            headers
              (int_of_string_opt
                 (String.trim (String.sub line 15 (String.length line - 15))))
          else headers len
    in
    match headers None with
    | None -> None
    | Some len when len < 0 || len > 67_108_864 -> None
    | Some len ->
        let buf = Bytes.create len in
        (try In_channel.really_input stdin buf 0 len |> ignore
         with End_of_file -> ());
        Some (Bytes.to_string buf)
  in
  let send json =
    let body = json_to_string json in
    Printf.printf "Content-Length: %d\r\n\r\n%s" (String.length body) body;
    flush stdout
  in
  let respond id result =
    send (JObj [ ("jsonrpc", JStr "2.0"); ("id", id); ("result", result) ])
  in
  let respond_error id code message =
    send
      (JObj
         [
           ("jsonrpc", JStr "2.0");
           ("id", id);
           ( "error",
             JObj
               [ ("code", JNum (float_of_int code)); ("message", JStr message) ]
           );
         ])
  in
  let publish_with_dependents uri text =
    Driver_lsp_publish.publish publisher ~send ~roots:!roots
      ~documents:!documents ~target ~uri text
  in
  let doc_params params =
    let td = Option.value (field "textDocument" params) ~default:JNull in
    let uri =
      Option.value (Option.bind (field "uri" td) as_string) ~default:""
    in
    let text = Option.value (List.assoc_opt uri !documents) ~default:"" in
    let pos = Option.value (field "position" params) ~default:JNull in
    let line =
      Option.value (Option.bind (field "line" pos) as_int) ~default:0
    in
    let character =
      Option.value (Option.bind (field "character" pos) as_int) ~default:0
    in
    (uri, text, Driver_lsp_pos.offset_of_position text line character)
  in
  let location_json uri text start stop =
    JObj
      [
        ("uri", JStr uri); ("range", Driver_lsp_pos.range_json text start stop);
      ]
  in
  let decl_location (decl : decl) =
    if decl.dspan = Span.dummy then None
    else
      match text_of_uri ~documents:!documents decl.duri with
      | Some decl_text ->
          Some
            (location_json decl.duri decl_text decl.dspan.Span.start_off
               decl.dspan.end_off)
      | None -> None
  in
  (* Definition of an import alias, at its binding or at a use, is
     the imported file. Jumping to the binding line itself reads as
     ctrl-click doing nothing. *)
  let definition_location uri (decl : decl) =
    match (decl.dkind, decl.dimport) with
    | KModule, Some literal -> (
        match module_text ~roots:!roots ~documents:!documents ~uri literal with
        | Some (dep_uri, dep_text) -> Some (location_json dep_uri dep_text 0 0)
        | None -> decl_location decl)
    | _ -> decl_location decl
  in
  let handle method_ id is_request params =
    match method_ with
    | "initialize" ->
        roots := Driver_lsp_pos.workspace_roots_of_params params;
        respond id
          (JObj
             [
               ("capabilities", capabilities);
               ( "serverInfo",
                 JObj [ ("name", JStr "va-lsp"); ("version", JStr "0.1.0") ] );
             ])
    | "initialized" | "$/cancelRequest" | "$/setTrace" -> ()
    | "shutdown" ->
        shutdown := true;
        if is_request then respond id JNull
    | "exit" -> raise Exit
    | "textDocument/didOpen" | "textDocument/didChange" ->
        let td = Option.value (field "textDocument" params) ~default:JNull in
        let uri =
          Option.value (Option.bind (field "uri" td) as_string) ~default:""
        in
        let text =
          match Option.bind (field "text" td) as_string with
          | Some t -> t
          | None -> (
              match field "contentChanges" params with
              | Some (JArr (change :: _)) ->
                  Option.value
                    (Option.bind (field "text" change) as_string)
                    ~default:""
              | _ -> "")
        in
        documents := (uri, text) :: List.remove_assoc uri !documents;
        publish_with_dependents uri text
    | "textDocument/didSave" ->
        let td = Option.value (field "textDocument" params) ~default:JNull in
        let uri =
          Option.value (Option.bind (field "uri" td) as_string) ~default:""
        in
        let text =
          match Option.bind (field "text" params) as_string with
          | Some t ->
              documents := (uri, t) :: List.remove_assoc uri !documents;
              t
          | None -> Option.value (List.assoc_opt uri !documents) ~default:""
        in
        publish_with_dependents uri text
    | "textDocument/didClose" ->
        let td = Option.value (field "textDocument" params) ~default:JNull in
        let uri =
          Option.value (Option.bind (field "uri" td) as_string) ~default:""
        in
        documents := List.remove_assoc uri !documents;
        Driver_lsp_publish.dependents publisher ~send ~roots:!roots
          ~documents:!documents ~target ~changed_uri:uri;
        send
          (JObj
             [
               ("jsonrpc", JStr "2.0");
               ("method", JStr "textDocument/publishDiagnostics");
               ("params", JObj [ ("uri", JStr uri); ("diagnostics", JArr []) ]);
             ])
    | "textDocument/formatting" ->
        let _uri, text, _ = doc_params params in
        let formatted = format_source text in
        respond id
          (JArr
             [
               JObj
                 [
                   ( "range",
                     Driver_lsp_pos.range_json text 0 (String.length text) );
                   ("newText", JStr formatted);
                 ];
             ])
    | "textDocument/hover" -> (
        let uri, text, offset = doc_params params in
        match Driver_lsp_intrinsics.at text offset with
        | Some (intrinsic, start, stop) ->
            respond id
              (Driver_lsp_intrinsics.hover_json text intrinsic start stop)
        | None -> (
            match
              Driver_lsp_refs.target_at ~roots:!roots ~documents:!documents
                ~target uri text offset
            with
            | Some info -> (
                match info.Driver_lsp_refs.decl with
                | Some decl ->
                    let decl =
                      match
                        Driver_lsp_types.enrich_decls
                          ~cache:(Driver_lsp_publish.cache publisher)
                          ~roots:!roots ~documents:!documents ~target [ decl ]
                      with
                      | enriched :: _ -> enriched
                      | [] -> decl
                    in
                    let value =
                      "```va\n"
                      ^ (if decl.dhover <> "" then decl.dhover else decl.ddetail)
                      ^ "\n```"
                      ^ if decl.ddoc = "" then "" else "\n\n" ^ decl.ddoc
                    in
                    let start, stop = info.Driver_lsp_refs.word_span in
                    respond id
                      (JObj
                         [
                           ( "contents",
                             JObj
                               [
                                 ("kind", JStr "markdown"); ("value", JStr value);
                               ] );
                           ("range", Driver_lsp_pos.range_json text start stop);
                         ])
                | None -> respond id JNull)
            | None -> respond id JNull))
    | "textDocument/definition" -> (
        let uri, text, offset = doc_params params in
        (* Intrinsics have no source declaration. Null is deliberate:
           hover carries the signature, and a fake location would send
           the user somewhere meaningless. *)
        if Driver_lsp_intrinsics.at text offset <> None then respond id JNull
        else
          match
            Driver_lsp_refs.target_at ~roots:!roots ~documents:!documents
              ~target uri text offset
          with
          | Some { decl = Some decl; _ } -> (
              match definition_location uri decl with
              | Some location -> respond id location
              | None -> respond id JNull)
          | _ -> respond id JNull)
    | "textDocument/typeDefinition" -> (
        let uri, text, offset = doc_params params in
        match
          Driver_lsp_refs.target_at ~roots:!roots ~documents:!documents ~target
            uri text offset
        with
        | Some { decl = Some decl; _ } -> (
            match
              type_decl_of ~roots:!roots ~documents:!documents ~uri target text
                decl
            with
            | Some type_decl -> (
                match decl_location type_decl with
                | Some location -> respond id location
                | None -> respond id JNull)
            | None -> respond id JNull)
        | _ -> respond id JNull)
    | "textDocument/references" -> (
        let uri, text, offset = doc_params params in
        let include_declaration =
          match field "context" params with
          | Some context -> (
              match field "includeDeclaration" context with
              | Some (JBool b) -> b
              | _ -> true)
          | None -> true
        in
        match
          Driver_lsp_refs.target_at ~roots:!roots ~documents:!documents ~target
            uri text offset
        with
        | None -> respond id (JArr [])
        | Some info ->
            respond id
              (Driver_lsp_refs.locations_json ~include_declaration info
                 (Driver_lsp_refs.occurrences_of ~roots:!roots
                    ~documents:!documents ~target uri text info)))
    | "textDocument/prepareRename" -> (
        let uri, text, offset = doc_params params in
        match
          Driver_lsp_refs.target_at ~roots:!roots ~documents:!documents ~target
            uri text offset
        with
        | Some info when Driver_lsp_refs.renameable info ->
            let start, stop = info.Driver_lsp_refs.word_span in
            respond id
              (JObj
                 [
                   ("range", Driver_lsp_pos.range_json text start stop);
                   ("placeholder", JStr info.Driver_lsp_refs.word);
                 ])
        | _ -> respond id JNull)
    | "textDocument/rename" -> (
        let uri, text, offset = doc_params params in
        let new_name =
          Option.value
            (Option.bind (field "newName" params) as_string)
            ~default:""
        in
        match
          Driver_lsp_refs.target_at ~roots:!roots ~documents:!documents ~target
            uri text offset
        with
        | Some info when Driver_lsp_refs.renameable info && new_name <> "" ->
            respond id
              (Driver_lsp_refs.workspace_edit_json info ~new_name
                 (Driver_lsp_refs.occurrences_of ~roots:!roots
                    ~documents:!documents ~target uri text info))
        | _ -> respond id JNull)
    | "textDocument/completion" ->
        let uri, text, offset = doc_params params in
        respond id
          (JObj
             [
               ("isIncomplete", JBool false);
               ( "items",
                 JArr
                   (Driver_lsp_complete.completion
                      ~cache:(Driver_lsp_publish.cache publisher)
                      ~roots:!roots ~documents:!documents ~uri target text
                      offset) );
             ])
    | "completionItem/resolve" ->
        respond id
          (Driver_lsp_complete.resolve_item
             ~cache:(Driver_lsp_publish.cache publisher)
             ~roots:!roots ~documents:!documents ~target params)
    | "textDocument/signatureHelp" ->
        let uri, text, offset = doc_params params in
        respond id
          (Driver_lsp_complete.signature_help
             ~cache:(Driver_lsp_publish.cache publisher)
             ~roots:!roots ~documents:!documents ~uri target text offset)
    | "textDocument/documentSymbol" ->
        let uri, text, _ = doc_params params in
        respond id
          (JArr
             (Driver_lsp_symbols.document_symbols
                ~cache:(Driver_lsp_publish.cache publisher)
                ~roots:!roots ~documents:!documents ~uri target text))
    | "workspace/symbol" ->
        let query =
          Option.value
            (Option.bind (field "query" params) as_string)
            ~default:""
        in
        respond id
          (JArr
             (Driver_lsp_symbols.workspace_symbols
                ~cache:(Driver_lsp_publish.cache publisher)
                ~roots:!roots ~documents:!documents target query))
    | "textDocument/inlayHint" ->
        let uri, text, _ = doc_params params in
        let offset_of pos =
          let line =
            Option.value (Option.bind (field "line" pos) as_int) ~default:0
          in
          let character =
            Option.value (Option.bind (field "character" pos) as_int) ~default:0
          in
          Driver_lsp_pos.offset_of_position text line character
        in
        let range =
          match field "range" params with
          | Some range ->
              let start = Option.value (field "start" range) ~default:JNull in
              let stop = Option.value (field "end" range) ~default:JNull in
              (offset_of start, offset_of stop)
          | None -> (0, String.length text)
        in
        let hints =
          Driver_lsp_types.inlay_hints
            ~cache:(Driver_lsp_publish.cache publisher)
            ~roots:!roots ~documents:!documents ~uri ~target text ~range
        in
        let lo, hi = range in
        let intrinsic_hints =
          Driver_lsp_intrinsics.argument_hints target text
          |> List.filter (fun (offset, _, _) -> lo <= offset && offset <= hi)
          |> List.map (fun (offset, _, label) ->
              let line, character =
                Driver_lsp_pos.position_of_offset text offset
              in
              JObj
                [
                  ( "position",
                    JObj
                      [
                        ("line", JNum (float_of_int line));
                        ("character", JNum (float_of_int character));
                      ] );
                  ("label", JStr label);
                  ("kind", JNum 2.0);
                  ("paddingLeft", JBool false);
                  ("paddingRight", JBool true);
                ])
        in
        respond id (JArr (hints @ intrinsic_hints))
    | "textDocument/documentHighlight" -> (
        let uri, text, offset = doc_params params in
        match Driver_lsp_pos.word_at text offset with
        | None -> respond id (JArr [])
        | Some (word, _, _) ->
            respond id
              (JArr
                 (Driver_lsp_scan.occurrences target text word
                 |> List.map (fun (start, stop) ->
                     JObj
                       [
                         ("range", Driver_lsp_pos.range_json text start stop);
                         ( "kind",
                           JNum
                             (float_of_int
                                (Driver_lsp_scan.highlight_kind target text
                                   start)) );
                       ]))))
    | "textDocument/foldingRange" ->
        let _uri, text, _ = doc_params params in
        respond id (JArr (Driver_lsp_scan.folding_ranges target text))
    | "textDocument/selectionRange" ->
        let _uri, text, _ = doc_params params in
        let positions =
          match field "positions" params with
          | Some (JArr positions) -> positions
          | _ -> []
        in
        respond id
          (JArr
             (List.map
                (fun pos ->
                  let line =
                    Option.value
                      (Option.bind (field "line" pos) as_int)
                      ~default:0
                  in
                  let character =
                    Option.value
                      (Option.bind (field "character" pos) as_int)
                      ~default:0
                  in
                  Driver_lsp_scan.selection_range target text
                    (Driver_lsp_pos.offset_of_position text line character))
                positions))
    | "textDocument/semanticTokens/full" ->
        let uri, text, _ = doc_params params in
        respond id (Driver_lsp_semantic.full ~uri target text)
    | "textDocument/codeAction" ->
        let uri, text, _ = doc_params params in
        let only =
          match field "context" params with
          | Some context -> (
              match field "only" context with
              | Some (JArr kinds) -> List.filter_map as_string kinds
              | _ -> [])
          | None -> []
        in
        let wanted kind =
          only = []
          || List.exists
               (fun prefix ->
                 kind = prefix || String.starts_with ~prefix:(prefix ^ ".") kind)
               only
        in
        let formatted = format_source text in
        let format_actions =
          if formatted = text || not (wanted "source.format") then []
          else
            [
              JObj
                [
                  ("title", JStr "Format document");
                  ("kind", JStr "source.format");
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
                                        ( "range",
                                          Driver_lsp_pos.range_json text 0
                                            (String.length text) );
                                        ("newText", JStr formatted);
                                      ];
                                  ] );
                            ] );
                      ] );
                ];
            ]
        in
        let organize_actions =
          if wanted "source.organizeImports" then
            Driver_lsp_refs.organize_imports uri text
          else []
        in
        let range =
          let offset_of pos =
            let line =
              Option.value (Option.bind (field "line" pos) as_int) ~default:0
            in
            let character =
              Option.value
                (Option.bind (field "character" pos) as_int)
                ~default:0
            in
            Driver_lsp_pos.offset_of_position text line character
          in
          match field "range" params with
          | Some range ->
              let start = Option.value (field "start" range) ~default:JNull in
              let stop = Option.value (field "end" range) ~default:JNull in
              (offset_of start, offset_of stop)
          | None -> (0, String.length text)
        in
        let actions =
          Driver_lsp_actions.code_actions
            ~cache:(Driver_lsp_publish.cache publisher)
            ~roots:!roots ~documents:!documents ~uri target text ~range ~only
        in
        respond id (JArr (actions @ format_actions @ organize_actions))
    | _ ->
        if is_request then
          respond_error id (-32601) ("method not found: " ^ method_)
  in
  let rec loop () =
    match read_message () with
    | None -> ()
    | Some msg ->
        (match parse_json msg with
        | None -> respond_error JNull (-32700) "parse error"
        | Some json -> (
            let method_ =
              Option.value
                (Option.bind (field "method" json) as_string)
                ~default:""
            in
            let id_field = field "id" json in
            let is_request = id_field <> None in
            let id = Option.value id_field ~default:JNull in
            let params = Option.value (field "params" json) ~default:JNull in
            if !shutdown && method_ <> "exit" then
              if is_request then
                respond_error id (-32600) "server is shutting down; send exit"
              else ()
            else
              try handle method_ id is_request params with
              | Exit -> raise Exit
              | exn ->
                  if is_request then
                    respond_error id (-32603)
                      ("internal error: " ^ Printexc.to_string exn)));
        loop ()
  in
  try loop () with Exit -> ()
