open Va_base
open Driver_lsp_json
open Driver_lsp_decls
open Driver_lsp_resolve
open Driver_lsp_route

(* Language server: JSON-RPC over stdio, UTF-16 positions on the wire,
   UTF-8 byte offsets inside (Driver_lsp_pos). Analysis reuses the
   parser and HIR lowering, so editor diagnostics match the compiler. *)

let run ~target ~format_source =
  let documents = ref [] in
  (* Workspace roots from initialize, for locating the standard
     library source tree. The editor's working directory and the
     binary's location do not reliably name it. *)
  let roots = ref [] in
  let publisher = Driver_lsp_publish.create () in
  let lens_cache = Driver_lsp_lens.create () in
  let semantic_cache = Driver_lsp_semantic.create_cache () in
  (* Document versions, to drop a change that arrives older than
     the buffer it would edit. Equal versions still apply: some
     clients reuse a version, and refusing would desync worse. *)
  let versions = ref [] in
  (* Document kind per open URI, from the didOpen languageId and
     file name (Driver_lsp_route). Manifest buffers get manifest
     features only, foreign buffers (any other .toml, or a non-VA
     languageId) get nothing, whatever a client sends. *)
  let kinds = ref [] in
  let kind_of uri =
    Option.value (List.assoc_opt uri !kinds) ~default:(kind_of_uri uri)
  in
  (* Which refresh requests the client declared support for at
     initialize. Sending one the client never declared is a
     protocol error, so each is gated on its own flag. *)
  let refresh_support = ref [] in
  let next_request_id = ref 0 in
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
  let send_refresh method_ =
    if List.mem method_ !refresh_support then (
      incr next_request_id;
      send
        (JObj
           [
             ("jsonrpc", JStr "2.0");
             ("id", JStr ("va-refresh-" ^ string_of_int !next_request_id));
             ("method", JStr method_);
             ("params", JNull);
           ]))
  in
  let uri_of_params params =
    let td = Option.value (field "textDocument" params) ~default:JNull in
    Option.value (Option.bind (field "uri" td) as_string) ~default:""
  in
  let range_offsets text params =
    let offset_of pos =
      let line =
        Option.value (Option.bind (field "line" pos) as_int) ~default:0
      in
      let character =
        Option.value (Option.bind (field "character" pos) as_int) ~default:0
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
  let handle method_ id is_request params =
    (* Routing gates: VA-only features answer [empty] for manifest
       and foreign documents; manifest features answer only for
       va.toml. *)
    let va_or uri empty compute =
      respond id (if kind_of uri <> Va then empty else compute ())
    in
    let by_kind uri ~manifest ~va ~foreign =
      respond id
        (match kind_of uri with
        | Manifest -> manifest ()
        | Va -> va ()
        | Foreign -> foreign)
    in
    match method_ with
    | "initialize" ->
        roots := Driver_lsp_pos.workspace_roots_of_params params;
        let workspace_caps =
          match field "capabilities" params with
          | Some caps -> Option.value (field "workspace" caps) ~default:JNull
          | None -> JNull
        in
        refresh_support :=
          List.filter_map
            (fun (feature, method_) ->
              match field feature workspace_caps with
              | Some caps -> (
                  match field "refreshSupport" caps with
                  | Some (JBool true) -> Some method_
                  | _ -> None)
              | None -> None)
            [
              ("semanticTokens", "workspace/semanticTokens/refresh");
              ("inlayHint", "workspace/inlayHint/refresh");
              ("codeLens", "workspace/codeLens/refresh");
            ];
        respond id
          (JObj
             [
               ("capabilities", Driver_lsp_capabilities.capabilities);
               ( "serverInfo",
                 JObj [ ("name", JStr "va-lsp"); ("version", JStr "0.1.0") ] );
             ])
    | "initialized" | "$/cancelRequest" | "$/setTrace" -> ()
    | "shutdown" ->
        shutdown := true;
        if is_request then respond id JNull
    | "exit" -> raise Exit
    | "textDocument/didOpen" -> (
        let uri = uri_of_params params in
        let td = Option.value (field "textDocument" params) ~default:JNull in
        let language_id = Option.bind (field "languageId" td) as_string in
        let kind = classify ~language_id uri in
        kinds := (uri, kind) :: List.remove_assoc uri !kinds;
        match kind with
        | Foreign ->
            (* Not ours. Publish an empty diagnostic set once so
               stale VA diagnostics from an older server clear, then
               never store or analyze the buffer. *)
            send (empty_diagnostics uri)
        | Manifest | Va -> (
            match Driver_lsp_sync.did_open ~documents ~versions params with
            | Some (uri, text) ->
                Driver_lsp_lens.invalidate lens_cache;
                publish_with_dependents uri text
            | None -> ()))
    | "textDocument/didChange" -> (
        if kind_of (uri_of_params params) = Foreign then ()
        else
          match Driver_lsp_sync.did_change ~documents ~versions params with
          | Some (uri, text) ->
              Driver_lsp_lens.invalidate lens_cache;
              publish_with_dependents uri text
          | None -> ())
    | "textDocument/didSave" ->
        let uri = uri_of_params params in
        if kind_of uri <> Foreign then (
          let text =
            match Option.bind (field "text" params) as_string with
            | Some t ->
                documents := (uri, t) :: List.remove_assoc uri !documents;
                t
            | None -> Option.value (List.assoc_opt uri !documents) ~default:""
          in
          Driver_lsp_lens.invalidate lens_cache;
          publish_with_dependents uri text)
    | "textDocument/didClose" ->
        let uri = uri_of_params params in
        documents := List.remove_assoc uri !documents;
        versions := List.remove_assoc uri !versions;
        kinds := List.remove_assoc uri !kinds;
        Driver_lsp_lens.invalidate lens_cache;
        Driver_lsp_semantic.forget semantic_cache ~uri;
        Driver_lsp_publish.dependents publisher ~send ~roots:!roots
          ~documents:!documents ~target ~changed_uri:uri;
        Driver_lsp_publish.forget publisher ~uri;
        send (empty_diagnostics uri)
    | "workspace/didChangeWorkspaceFolders" ->
        roots := Driver_lsp_pos.apply_workspace_folder_change !roots params;
        Driver_lsp_diag.invalidate_type_analyses
          (Driver_lsp_publish.cache publisher);
        Driver_lsp_publish.republish_all publisher ~send ~roots:!roots
          ~documents:!documents ~target
    | "workspace/didChangeWatchedFiles" ->
        let changes =
          match field "changes" params with
          | Some (JArr changes) -> changes
          | _ -> []
        in
        if
          Driver_lsp_publish.watched publisher ~send ~roots:!roots
            ~documents:!documents ~target changes
        then (
          Driver_lsp_diag.invalidate_type_analyses
            (Driver_lsp_publish.cache publisher);
          Driver_lsp_lens.invalidate lens_cache;
          (* Highlights, hints, and lens counts may all have moved
             with the files on disk; ask the client to re-request
             the ones it declared refresh support for. *)
          List.iter send_refresh
            [
              "workspace/semanticTokens/refresh";
              "workspace/inlayHint/refresh";
              "workspace/codeLens/refresh";
            ])
    | "textDocument/formatting" ->
        let uri, text, _ = doc_params params in
        (* No manifest formatter: reformatting user TOML would
           destroy comments and layout choices. Foreign documents
           are not ours to format either. *)
        if kind_of uri <> Va then respond id (JArr [])
        else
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
    | "textDocument/rangeFormatting" ->
        let uri, text, _ = doc_params params in
        va_or uri (JArr []) (fun () ->
            JArr
              (Driver_lsp_format.range_edits ~format_source text
                 (range_offsets text params)))
    | "textDocument/onTypeFormatting" ->
        let uri, text, offset = doc_params params in
        if kind_of uri <> Va then respond id (JArr [])
        else
          let ch =
            Option.value (Option.bind (field "ch" params) as_string) ~default:""
          in
          let options = Option.value (field "options" params) ~default:JNull in
          let tab_size =
            Option.value
              (Option.bind (field "tabSize" options) as_int)
              ~default:4
          in
          let insert_spaces =
            match field "insertSpaces" options with
            | Some (JBool b) -> b
            | _ -> true
          in
          respond id
            (JArr
               (Driver_lsp_format.on_type_edits target text offset ~ch ~tab_size
                  ~insert_spaces))
    | "textDocument/hover" ->
        let uri, text, offset = doc_params params in
        by_kind uri ~foreign:JNull
          ~manifest:(fun () -> Driver_lsp_manifest.hover ~uri text offset)
          ~va:(fun () ->
            Driver_lsp_goto.hover
              ~cache:(Driver_lsp_publish.cache publisher)
              ~roots:!roots ~documents:!documents ~target ~uri text offset)
    | "textDocument/definition" ->
        let uri, text, offset = doc_params params in
        by_kind uri ~foreign:JNull
          ~manifest:(fun () -> Driver_lsp_manifest.definition ~uri text offset)
          ~va:(fun () ->
            Driver_lsp_goto.definition ~roots:!roots ~documents:!documents
              ~target ~uri text offset)
    | "textDocument/typeDefinition" ->
        let uri, text, offset = doc_params params in
        va_or uri JNull (fun () ->
            Driver_lsp_goto.type_definition ~roots:!roots ~documents:!documents
              ~target ~uri text offset)
    | "textDocument/references" -> (
        let uri, text, offset = doc_params params in
        if kind_of uri <> Va then respond id (JArr [])
        else
          let include_declaration =
            match field "context" params with
            | Some context -> (
                match field "includeDeclaration" context with
                | Some (JBool b) -> b
                | _ -> true)
            | None -> true
          in
          match
            Driver_lsp_refs.target_at ~roots:!roots ~documents:!documents
              ~target uri text offset
          with
          | None -> respond id (JArr [])
          | Some info ->
              respond id
                (Driver_lsp_refs.locations_json ~include_declaration info
                   (Driver_lsp_refs.occurrences_of ~roots:!roots
                      ~documents:!documents ~target uri text info)))
    | "textDocument/prepareRename" -> (
        let uri, text, offset = doc_params params in
        if kind_of uri <> Va then respond id JNull
        else
          match
            Driver_lsp_refs.target_at ~roots:!roots ~documents:!documents
              ~target uri text offset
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
        if kind_of uri <> Va then respond id JNull
        else
          let new_name =
            Option.value
              (Option.bind (field "newName" params) as_string)
              ~default:""
          in
          match
            Driver_lsp_refs.target_at ~roots:!roots ~documents:!documents
              ~target uri text offset
          with
          | Some info when Driver_lsp_refs.renameable info && new_name <> "" ->
              respond id
                (Driver_lsp_refs.workspace_edit_json info ~new_name
                   (Driver_lsp_refs.occurrences_of ~roots:!roots
                      ~documents:!documents ~target uri text info))
          | _ -> respond id JNull)
    | "textDocument/completion" ->
        let uri, text, offset = doc_params params in
        let trigger =
          Option.bind (field "context" params) (fun context ->
              Option.bind (field "triggerCharacter" context) as_string)
        in
        let items (incomplete, items) =
          JObj [ ("isIncomplete", JBool incomplete); ("items", JArr items) ]
        in
        by_kind uri
          ~foreign:(items (false, []))
          ~manifest:(fun () ->
            items (Driver_lsp_manifest.completion ~uri ?trigger text offset))
          ~va:(fun () ->
            items
              (Driver_lsp_complete.completion
                 ~cache:(Driver_lsp_publish.cache publisher)
                 ~roots:!roots ~documents:!documents ~uri ?trigger target text
                 offset))
    | "completionItem/resolve" ->
        respond id
          (Driver_lsp_complete.resolve_item
             ~cache:(Driver_lsp_publish.cache publisher)
             ~roots:!roots ~documents:!documents ~target params)
    | "textDocument/signatureHelp" ->
        let uri, text, offset = doc_params params in
        va_or uri JNull (fun () ->
            Driver_lsp_complete.signature_help
              ~cache:(Driver_lsp_publish.cache publisher)
              ~roots:!roots ~documents:!documents ~uri target text offset)
    | "textDocument/documentSymbol" ->
        let uri, text, _ = doc_params params in
        by_kind uri ~foreign:(JArr [])
          ~manifest:(fun () -> JArr (Driver_lsp_manifest.document_symbols text))
          ~va:(fun () ->
            JArr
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
                ~roots:!roots
                ~documents:
                  (List.filter (fun (uri, _) -> kind_of uri = Va) !documents)
                target query))
    | "textDocument/inlayHint" ->
        let uri, text, _ = doc_params params in
        va_or uri (JArr []) (fun () ->
            JArr
              (Driver_lsp_types.inlay_hints
                 ~cache:(Driver_lsp_publish.cache publisher)
                 ~roots:!roots ~documents:!documents ~uri ~target text
                 ~range:(range_offsets text params)))
    | "textDocument/documentHighlight" -> (
        let uri, text, offset = doc_params params in
        if kind_of uri <> Va then respond id (JArr [])
        else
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
        let uri, text, _ = doc_params params in
        va_or uri (JArr []) (fun () ->
            JArr (Driver_lsp_scan.folding_ranges target text))
    | "textDocument/selectionRange" ->
        let uri, text, _ = doc_params params in
        if kind_of uri <> Va then respond id JNull
        else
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
        va_or uri
          (JObj [ ("data", JArr []) ])
          (fun () -> Driver_lsp_semantic.full semantic_cache ~uri target text)
    | "textDocument/semanticTokens/full/delta" ->
        let uri, text, _ = doc_params params in
        let previous_result_id =
          Option.value
            (Option.bind (field "previousResultId" params) as_string)
            ~default:""
        in
        va_or uri
          (JObj [ ("data", JArr []) ])
          (fun () ->
            Driver_lsp_semantic.full_delta semantic_cache ~uri
              ~previous_result_id target text)
    | "textDocument/semanticTokens/range" ->
        let uri, text, _ = doc_params params in
        va_or uri
          (JObj [ ("data", JArr []) ])
          (fun () ->
            Driver_lsp_semantic.range ~uri target text
              (range_offsets text params))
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
        respond id
          (JArr
             (Driver_lsp_actions.dispatch
                ~cache:(Driver_lsp_publish.cache publisher)
                ~roots:!roots ~documents:!documents ~uri target text
                ~range:(range_offsets text params)
                ~only ~format_source))
    | "textDocument/prepareCallHierarchy" ->
        let uri, text, offset = doc_params params in
        va_or uri (JArr []) (fun () ->
            Driver_lsp_calls.prepare ~roots:!roots ~documents:!documents ~target
              uri text offset)
    | "callHierarchy/incomingCalls" ->
        respond id
          (Driver_lsp_calls.incoming ~roots:!roots ~documents:!documents ~target
             params)
    | "callHierarchy/outgoingCalls" ->
        respond id
          (Driver_lsp_calls.outgoing ~roots:!roots ~documents:!documents ~target
             params)
    | "textDocument/declaration" ->
        let uri, text, offset = doc_params params in
        va_or uri JNull (fun () ->
            Driver_lsp_nav.declaration ~roots:!roots ~documents:!documents
              ~target uri text offset)
    | "textDocument/implementation" ->
        let uri, text, offset = doc_params params in
        va_or uri JNull (fun () ->
            Driver_lsp_nav.implementation ~roots:!roots ~documents:!documents
              ~target uri text offset)
    | "textDocument/codeLens" ->
        let uri, text, _ = doc_params params in
        va_or uri (JArr []) (fun () ->
            JArr (Driver_lsp_lens.lenses ~documents:!documents ~target uri text))
    | "codeLens/resolve" ->
        respond id
          (Driver_lsp_lens.resolve lens_cache ~roots:!roots
             ~documents:!documents ~target params)
    | "textDocument/documentLink" ->
        let uri, text, _ = doc_params params in
        va_or uri (JArr []) (fun () ->
            Driver_lsp_nav.document_links ~roots:!roots ~documents:!documents
              ~target uri text)
    | "documentLink/resolve" ->
        (* Targets are computed inline, so resolve returns the link. *)
        respond id params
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
            if method_ = "" then
              (* A response to a server request, such as a refresh.
                 Nothing to do with it. *)
              ()
            else if !shutdown && method_ <> "exit" then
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
