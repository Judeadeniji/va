open Driver_lsp_json
module Parse = Driver_lsp_manifest_parse

(* Manifest diagnostics reuse the resolver's own wording from
   [Driver_package.parse_manifest_text]; this module only places
   each message on the section or key it names. *)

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

(* A message naming a quoted value that an entry actually holds (a
   path that must be relative, an alias target, a pinned revision)
   blames that value string, not the key. Example strings in the
   message match no entry value, so they never steal the span. *)
let quoted_value_span doc message =
  let rec quoted_from i =
    match String.index_from_opt message i '"' with
    | None -> None
    | Some open_ -> (
        match String.index_from_opt message (open_ + 1) '"' with
        | None -> None
        | Some close -> (
            let value = String.sub message (open_ + 1) (close - open_ - 1) in
            (* An @import("...") spelling in the message names the
               import, not a manifest value, even when a value happens
               to spell the same string. *)
            if open_ >= 8 && String.sub message (open_ - 8) 8 = "@import(" then
              quoted_from (close + 1)
            else
              match
                List.find_opt
                  (fun e -> e.Parse.evalue = Some value)
                  doc.Parse.entries
              with
              | Some entry -> Some entry.Parse.evalue_span
              | None -> quoted_from (close + 1)))
  in
  quoted_from 0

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
  (* A value complaint ("must be ...", "must not be empty") about a
     named key blames the value written for it. *)
  let value_complaint_span =
    if
      (not (String.contains message '\n'))
      &&
      let contains sub =
        let n = String.length message and m = String.length sub in
        let rec go i =
          i + m <= n && (String.sub message i m = sub || go (i + 1))
        in
        go 0
      in
      contains "must be" || contains "must not"
    then
      let sec = bracketed message in
      List.find_opt
        (fun e ->
          (match sec with
            | Some sec -> String.concat "." e.Parse.esection = sec
            | None -> true)
          && List.exists
               (fun key ->
                 backquoted message = Some key
                 || String.starts_with
                      ~prefix:
                        ("[" ^ Option.value sec ~default:"" ^ "] " ^ key ^ " ")
                      message)
               e.Parse.ekey)
        doc.Parse.entries
      |> Option.map (fun e -> e.Parse.evalue_span)
    else None
  in
  match
    match value_complaint_span with
    | Some _ as span -> span
    | None -> quoted_value_span doc message
  with
  | Some span -> span
  | None -> (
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
      | None, None -> first_line)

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
