open Va_base

(* LSP server (D-TOO-6): JSON-RPC over stdio with diagnostics publishing,
   formatting, hover, definition, references, and rename. Documents are
   kept in memory; analysis reuses the parser and HIR lowering. *)

type json =
  | JNull
  | JBool of bool
  | JNum of float
  | JStr of string
  | JArr of json list
  | JObj of (string * json) list

exception Json_fail

let parse_json s =
  let n = String.length s in
  let i = ref 0 in
  let peek () = if !i < n then s.[!i] else '\000' in
  let skip () =
    while !i < n && (s.[!i] = ' ' || s.[!i] = '\t' || s.[!i] = '\n' || s.[!i] = '\r') do
      incr i
    done
  in
  let expect c =
    skip ();
    if peek () <> c then raise Json_fail;
    incr i
  in
  let parse_string () =
    expect '"';
    let buf = Buffer.create 64 in
    let rec go () =
      if !i >= n then raise Json_fail;
      match s.[!i] with
      | '"' -> incr i
      | '\\' ->
          incr i;
          if !i >= n then raise Json_fail;
          (match s.[!i] with
          | 'n' -> Buffer.add_char buf '\n'
          | 't' -> Buffer.add_char buf '\t'
          | 'r' -> Buffer.add_char buf '\r'
          | 'b' -> Buffer.add_char buf '\b'
          | 'f' -> Buffer.add_char buf '\012'
          | '/' -> Buffer.add_char buf '/'
          | '\\' -> Buffer.add_char buf '\\'
          | '"' -> Buffer.add_char buf '"'
          | 'u' ->
              if !i + 4 >= n then raise Json_fail;
              let hex = String.sub s (!i + 1) 4 in
              let code = int_of_string_opt ("0x" ^ hex) in
              (match code with
              | Some c when c < 128 -> Buffer.add_char buf (Char.chr c)
              | Some c ->
                  Buffer.add_utf_8_uchar buf (Uchar.of_int c)
              | None -> raise Json_fail);
              i := !i + 4
          | _ -> raise Json_fail);
          incr i;
          go ()
      | c ->
          Buffer.add_char buf c;
          incr i;
          go ()
    in
    go ();
    Buffer.contents buf
  in
  let rec value () =
    skip ();
    match peek () with
    | '{' ->
        incr i;
        skip ();
        if peek () = '}' then (
          incr i;
          JObj [])
        else
          let rec fields acc =
            skip ();
            let key = parse_string () in
            expect ':';
            let v = value () in
            skip ();
            match peek () with
            | ',' ->
                incr i;
                fields ((key, v) :: acc)
            | '}' ->
                incr i;
                JObj (List.rev ((key, v) :: acc))
            | _ -> raise Json_fail
          in
          fields []
    | '[' ->
        incr i;
        skip ();
        if peek () = ']' then (
          incr i;
          JArr [])
        else
          let rec elems acc =
            let v = value () in
            skip ();
            match peek () with
            | ',' ->
                incr i;
                elems (v :: acc)
            | ']' ->
                incr i;
                JArr (List.rev (v :: acc))
            | _ -> raise Json_fail
          in
          elems []
    | '"' -> JStr (parse_string ())
    | 't' ->
        if String.sub s !i 4 = "true" then (
          i := !i + 4;
          JBool true)
        else raise Json_fail
    | 'f' ->
        if String.sub s !i 5 = "false" then (
          i := !i + 5;
          JBool false)
        else raise Json_fail
    | 'n' ->
        if String.sub s !i 4 = "null" then (
          i := !i + 4;
          JNull)
        else raise Json_fail
    | _ ->
        let start = !i in
        while
          !i < n
          && (let c = s.[!i] in
              (c >= '0' && c <= '9') || c = '-' || c = '+' || c = '.'
              || c = 'e' || c = 'E')
        do
          incr i
        done;
        if !i = start then raise Json_fail;
        (match float_of_string_opt (String.sub s start (!i - start)) with
        | Some f -> JNum f
        | None -> raise Json_fail)
  in
  try Some (value ()) with Json_fail | Invalid_argument _ -> None

let escape_json s =
  let buf = Buffer.create (String.length s + 8) in
  String.iter
    (function
      | '"' -> Buffer.add_string buf "\\\""
      | '\\' -> Buffer.add_string buf "\\\\"
      | '\n' -> Buffer.add_string buf "\\n"
      | '\r' -> Buffer.add_string buf "\\r"
      | '\t' -> Buffer.add_string buf "\\t"
      | c when Char.code c < 32 ->
          Buffer.add_string buf (Printf.sprintf "\\u%04x" (Char.code c))
      | c -> Buffer.add_char buf c)
    s;
  Buffer.contents buf

let rec json_to_string = function
  | JNull -> "null"
  | JBool b -> string_of_bool b
  | JNum f ->
      if f = Float.round f && Float.abs f < 1e15 then
        string_of_int (int_of_float f)
      else Printf.sprintf "%g" f
  | JStr s -> "\"" ^ escape_json s ^ "\""
  | JArr xs -> "[" ^ String.concat "," (List.map json_to_string xs) ^ "]"
  | JObj fields ->
      "{"
      ^ String.concat ","
          (List.map
             (fun (k, v) -> "\"" ^ escape_json k ^ "\":" ^ json_to_string v)
             fields)
      ^ "}"

let field name = function
  | JObj fields -> List.assoc_opt name fields
  | _ -> None

let as_string = function JStr s -> Some s | _ -> None
let as_int = function JNum f -> Some (int_of_float f) | _ -> None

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
        JObj [ ("line", JNum (float_of_int sl)); ("character", JNum (float_of_int sc)) ] );
      ( "end",
        JObj [ ("line", JNum (float_of_int el)); ("character", JNum (float_of_int ec)) ] );
    ]

let word_at text offset =
  let n = String.length text in
  let is_word c =
    (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
    || (c >= '0' && c <= '9') || c = '_'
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
    (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
    || (c >= '0' && c <= '9') || c = '_'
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

type decl = { dname : string; dspan : Span.t; ddetail : string }

let declarations target text =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  List.filter_map
    (fun (item : Va_syntax.Ast.item) ->
      let docs =
        String.concat "\n"
          (List.map (fun (d : Va_syntax.Ast.doc) -> d.dtext) item.idocs)
      in
      let with_docs detail =
        if docs = "" then detail else detail ^ "\n\n" ^ docs
      in
      match item.idesc with
      | Va_syntax.Ast.Item_fn f ->
          Some
            {
              dname = f.fname.name;
              dspan = f.fname.nspan;
              ddetail =
                with_docs
                  (Printf.sprintf "fn %s(...)" f.fname.name);
            }
      | Va_syntax.Ast.Item_struct s ->
          Some
            {
              dname = s.sname.name;
              dspan = s.sname.nspan;
              ddetail = with_docs ("struct " ^ s.sname.name);
            }
      | Va_syntax.Ast.Item_enum e ->
          Some
            {
              dname = e.ename.name;
              dspan = e.ename.nspan;
              ddetail = with_docs ("enum " ^ e.ename.name);
            }
      | Va_syntax.Ast.Item_type_alias a ->
          Some
            {
              dname = a.tname.name;
              dspan = a.tname.nspan;
              ddetail = with_docs ("type " ^ a.tname.name);
            }
      | Va_syntax.Ast.Item_binding b -> (
          match b.bpattern.pat_desc with
          | Va_syntax.Ast.Pat_name id ->
              Some
                {
                  dname = id.name;
                  dspan = id.nspan;
                  ddetail = with_docs ("binding " ^ id.name);
                }
          | _ -> None)
      | Va_syntax.Ast.Item_test _ | Va_syntax.Ast.Item_comptime _
      | Va_syntax.Ast.Item_invalid ->
          None)
    file.fitems

let diagnostics_of target text =
  match Va_hir.lower_module ~target text with
  | Ok _ -> []
  | Error diags -> diags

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
               [ ("code", JNum (float_of_int code)); ("message", JStr message) ] );
         ])
  in
  let publish_diagnostics uri text =
    let diags =
      List.map
        (fun (d : Diagnostic.t) ->
          JObj
            [
              ("range", range_json text d.span.Span.start_off d.span.Span.end_off);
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
        (diagnostics_of target text)
    in
    send
      (JObj
         [
           ("jsonrpc", JStr "2.0");
           ("method", JStr "textDocument/publishDiagnostics");
           ( "params",
             JObj [ ("uri", JStr uri); ("diagnostics", JArr diags) ] );
         ])
  in
  let doc_params params =
    let td = Option.value (field "textDocument" params) ~default:JNull in
    let uri =
      Option.value
        (Option.bind (field "uri" td) as_string)
        ~default:""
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
              Option.value (Option.bind (field "method" json) as_string)
                ~default:""
            in
            let id = Option.value (field "id" json) ~default:JNull in
            let params =
              Option.value (field "params" json) ~default:JNull
            in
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
                           ] );
                       ( "serverInfo",
                         JObj
                           [ ("name", JStr "va-lsp"); ("version", JStr "0.1.0") ] );
                     ])
            | "initialized" -> ()
            | "shutdown" -> respond id JNull
            | "exit" -> raise Exit
            | "textDocument/didOpen" | "textDocument/didChange" ->
                let td =
                  Option.value (field "textDocument" params) ~default:JNull
                in
                let uri =
                  Option.value (Option.bind (field "uri" td) as_string)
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
                documents :=
                  (uri, text) :: List.remove_assoc uri !documents;
                publish_diagnostics uri text
            | "textDocument/didClose" ->
                let td =
                  Option.value (field "textDocument" params) ~default:JNull
                in
                let uri =
                  Option.value (Option.bind (field "uri" td) as_string)
                    ~default:""
                in
                documents := List.remove_assoc uri !documents;
                send
                  (JObj
                     [
                       ("jsonrpc", JStr "2.0");
                       ("method", JStr "textDocument/publishDiagnostics");
                       ( "params",
                         JObj
                           [ ("uri", JStr uri); ("diagnostics", JArr []) ] );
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
                           ( "range",
                             range_json text 0 (String.length text) );
                           ("newText", JStr formatted);
                         ];
                     ])
            | "textDocument/hover" ->
                let _uri, text, offset = doc_params params in
                (match word_at text offset with
                | None -> respond id JNull
                | Some (word, start, stop) -> (
                    match
                      List.find_opt
                        (fun d -> d.dname = word)
                        (declarations target text)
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
                                       JStr
                                         ("```va\n" ^ decl.ddetail ^ "\n```") );
                                   ] );
                               ("range", range_json text start stop);
                             ])
                    | None -> respond id JNull))
            | "textDocument/definition" ->
                let uri, text, offset = doc_params params in
                (match word_at text offset with
                | None -> respond id JNull
                | Some (word, _, _) -> (
                    match
                      List.find_opt
                        (fun d -> d.dname = word)
                        (declarations target text)
                    with
                    | Some decl ->
                        respond id
                          (JObj
                             [
                               ("uri", JStr uri);
                               ( "range",
                                 range_json text decl.dspan.Span.start_off
                                   decl.dspan.Span.end_off );
                             ])
                    | None -> respond id JNull))
            | "textDocument/references" ->
                let uri, text, offset = doc_params params in
                (match word_at text offset with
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
            | "textDocument/rename" ->
                let uri, text, offset = doc_params params in
                let new_name =
                  Option.value
                    (Option.bind (field "newName" params) as_string)
                    ~default:""
                in
                (match word_at text offset with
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
            | _ ->
                if id <> JNull then
                  respond_error id (-32601)
                    ("method not found: " ^ method_));
            loop ())
  in
  try loop () with Exit -> ()
