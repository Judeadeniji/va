open Va_base
open Driver_lsp_json

(* LSP server (D-TOO-6): JSON-RPC over stdio with diagnostics publishing,
   formatting, hover, definition, references, and rename. Documents are
   kept in memory; analysis reuses the parser and HIR lowering. *)

let offset_of_position text line character =
  let n = String.length text in
  let rec go i l =
    if l = line then min n (i + character)
    else if i >= n then n
    else if text.[i] = '\n' then go (i + 1) (l + 1)
    else go (i + 1) l
  in
  go 0 0

let position_of_offset text offset =
  let offset = min offset (String.length text) in
  let line = ref 0 in
  let line_start = ref 0 in
  for i = 0 to offset - 1 do
    if text.[i] = '\n' then (
      incr line;
      line_start := i + 1)
  done;
  (!line, offset - !line_start)

let range_json text start_off end_off =
  let sl, sc = position_of_offset text start_off in
  let el, ec = position_of_offset text end_off in
  JObj
    [
      ( "start",
        JObj
          [
            ("line", JNum (float_of_int sl));
            ("character", JNum (float_of_int sc));
          ] );
      ( "end",
        JObj
          [
            ("line", JNum (float_of_int el));
            ("character", JNum (float_of_int ec));
          ] );
    ]

let word_at text offset =
  let n = String.length text in
  let is_word c =
    (c >= 'a' && c <= 'z')
    || (c >= 'A' && c <= 'Z')
    || (c >= '0' && c <= '9')
    || c = '_'
  in
  let offset = min offset (max 0 (n - 1)) in
  if n = 0 || not (is_word text.[offset]) then None
  else
    let start = ref offset in
    while !start > 0 && is_word text.[!start - 1] do
      decr start
    done;
    let stop = ref offset in
    while !stop < n && is_word text.[!stop] do
      incr stop
    done;
    Some (String.sub text !start (!stop - !start), !start, !stop)

let occurrences text word =
  let n = String.length text in
  let m = String.length word in
  let is_word c =
    (c >= 'a' && c <= 'z')
    || (c >= 'A' && c <= 'Z')
    || (c >= '0' && c <= '9')
    || c = '_'
  in
  let rec go i acc =
    if i + m > n then List.rev acc
    else if
      String.sub text i m = word
      && (i = 0 || not (is_word text.[i - 1]))
      && (i + m >= n || not (is_word text.[i + m]))
    then go (i + m) ((i, i + m) :: acc)
    else go (i + 1) acc
  in
  go 0 []

open Driver_lsp_decls

let run ~target ~format_source =
  let documents = ref [] in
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
  let publish_diagnostics uri text =
    let diags =
      List.map
        (fun (d : Diagnostic.t) ->
          JObj
            [
              ( "range",
                range_json text d.span.Span.start_off d.span.Span.end_off );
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
        (diagnostics_of ~documents:!documents ~uri target text)
    in
    send
      (JObj
         [
           ("jsonrpc", JStr "2.0");
           ("method", JStr "textDocument/publishDiagnostics");
           ("params", JObj [ ("uri", JStr uri); ("diagnostics", JArr diags) ]);
         ])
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
    (uri, text, offset_of_position text line character)
  in
  let rec loop () =
    match read_message () with
    | None -> ()
    | Some msg -> (
        match parse_json msg with
        | None -> loop ()
        | Some json ->
            let method_ =
              Option.value
                (Option.bind (field "method" json) as_string)
                ~default:""
            in
            let id = Option.value (field "id" json) ~default:JNull in
            let params = Option.value (field "params" json) ~default:JNull in
            (match method_ with
            | "initialize" ->
                respond id
                  (JObj
                     [
                       ( "capabilities",
                         JObj
                           [
                             ("textDocumentSync", JNum 1.0);
                             ("documentFormattingProvider", JBool true);
                             ("hoverProvider", JBool true);
                             ("definitionProvider", JBool true);
                             ("referencesProvider", JBool true);
                             ("renameProvider", JBool true);
                             ("completionProvider", JObj []);
                             ("codeActionProvider", JBool true);
                           ] );
                       ( "serverInfo",
                         JObj
                           [
                             ("name", JStr "va-lsp"); ("version", JStr "0.1.0");
                           ] );
                     ])
            | "initialized" -> ()
            | "shutdown" -> respond id JNull
            | "exit" -> raise Exit
            | "textDocument/didOpen" | "textDocument/didChange" ->
                let td =
                  Option.value (field "textDocument" params) ~default:JNull
                in
                let uri =
                  Option.value
                    (Option.bind (field "uri" td) as_string)
                    ~default:""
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
                publish_diagnostics uri text
            | "textDocument/didClose" ->
                let td =
                  Option.value (field "textDocument" params) ~default:JNull
                in
                let uri =
                  Option.value
                    (Option.bind (field "uri" td) as_string)
                    ~default:""
                in
                documents := List.remove_assoc uri !documents;
                send
                  (JObj
                     [
                       ("jsonrpc", JStr "2.0");
                       ("method", JStr "textDocument/publishDiagnostics");
                       ( "params",
                         JObj [ ("uri", JStr uri); ("diagnostics", JArr []) ] );
                     ])
            | "textDocument/formatting" ->
                let uri, text, _ = doc_params params in
                ignore uri;
                let formatted = format_source text in
                respond id
                  (JArr
                     [
                       JObj
                         [
                           ("range", range_json text 0 (String.length text));
                           ("newText", JStr formatted);
                         ];
                     ])
            | "textDocument/hover" -> (
                let _uri, text, offset = doc_params params in
                match word_at text offset with
                | None -> respond id JNull
                | Some (word, start, stop) -> (
                    match
                      List.find_opt
                        (fun d -> d.dname = word)
                        (all_declarations ~documents:!documents ~uri:_uri target
                           text)
                    with
                    | Some decl ->
                        respond id
                          (JObj
                             [
                               ( "contents",
                                 JObj
                                   [
                                     ("kind", JStr "markdown");
                                     ( "value",
                                       JStr ("```va\n" ^ decl.ddetail ^ "\n```")
                                     );
                                   ] );
                               ("range", range_json text start stop);
                             ])
                    | None -> respond id JNull))
            | "textDocument/definition" -> (
                let uri, text, offset = doc_params params in
                match word_at text offset with
                | None -> respond id JNull
                | Some (word, _, _) -> (
                    match
                      List.find_opt
                        (fun d -> d.dname = word)
                        (all_declarations ~documents:!documents ~uri target text)
                    with
                    | Some decl ->
                        let decl_text =
                          if decl.duri = uri then text
                          else
                            Option.value
                              (List.assoc_opt decl.duri !documents)
                              ~default:
                                (try
                                   In_channel.with_open_bin
                                     (path_of_uri decl.duri)
                                     In_channel.input_all
                                 with Sys_error _ -> text)
                        in
                        respond id
                          (JObj
                             [
                               ("uri", JStr decl.duri);
                               ( "range",
                                 range_json decl_text decl.dspan.Span.start_off
                                   decl.dspan.Span.end_off );
                             ])
                    | None -> respond id JNull))
            | "textDocument/references" -> (
                let uri, text, offset = doc_params params in
                match word_at text offset with
                | None -> respond id (JArr [])
                | Some (word, _, _) ->
                    respond id
                      (JArr
                         (List.map
                            (fun (start, stop) ->
                              JObj
                                [
                                  ("uri", JStr uri);
                                  ("range", range_json text start stop);
                                ])
                            (occurrences text word))))
            | "textDocument/rename" -> (
                let uri, text, offset = doc_params params in
                let new_name =
                  Option.value
                    (Option.bind (field "newName" params) as_string)
                    ~default:""
                in
                match word_at text offset with
                | None -> respond id JNull
                | Some (word, _, _) ->
                    respond id
                      (JObj
                         [
                           ( "changes",
                             JObj
                               [
                                 ( uri,
                                   JArr
                                     (List.map
                                        (fun (start, stop) ->
                                          JObj
                                            [
                                              ( "range",
                                                range_json text start stop );
                                              ("newText", JStr new_name);
                                            ])
                                        (occurrences text word)) );
                               ] );
                         ]))
            | "textDocument/completion" ->
                let uri, text, _offset = doc_params params in
                let keywords =
                  [
                    "fn";
                    "var";
                    "const";
                    "comptime";
                    "if";
                    "else";
                    "while";
                    "for";
                    "switch";
                    "return";
                    "break";
                    "continue";
                    "defer";
                    "errdefer";
                    "struct";
                    "enum";
                    "type";
                    "pub";
                    "unsafe";
                    "test";
                    "bench";
                    "true";
                    "false";
                    "null";
                  ]
                in
                let decl_items =
                  List.map
                    (fun d ->
                      JObj
                        [ ("label", JStr d.dname); ("detail", JStr d.ddetail) ])
                    (all_declarations ~documents:!documents ~uri target text)
                in
                let keyword_items =
                  List.map
                    (fun k ->
                      JObj [ ("label", JStr k); ("detail", JStr "keyword") ])
                    keywords
                in
                respond id (JArr (decl_items @ keyword_items))
            | "textDocument/codeAction" ->
                let uri, text, _offset = doc_params params in
                let formatted = format_source text in
                let actions =
                  if formatted = text then []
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
                                                  range_json text 0
                                                    (String.length text) );
                                                ("newText", JStr formatted);
                                              ];
                                          ] );
                                    ] );
                              ] );
                        ];
                    ]
                in
                respond id (JArr actions)
            | _ ->
                if id <> JNull then
                  respond_error id (-32601) ("method not found: " ^ method_));
            loop ())
  in
  try loop () with Exit -> ()
