type severity = Error | Warning | Note | Help

(* A mechanical fix a tool may apply without asking: replace
   [fix_span] with [fix_text], or with the source text of
   [fix_from_span] when the replacement is a slice of the original
   source (removing a redundant cast keeps its argument as written,
   and the typechecker that proves the cast redundant does not hold
   the source text). Exactly one of the two is set. Only fixes that
   cannot change what the program does carry a payload; anything
   that needs a choice stays a message. *)
type fix = {
  fix_title : string;
  fix_span : Span.t;
  fix_text : string option;
  fix_from_span : Span.t option;
}

type t = {
  severity : severity;
  code : string;
  message : string;
  span : Span.t;
  label : string option;
  secondary : (Span.t * string) list;
  children : t list;
  fix : fix option;
}

let make severity ?(code = "E0000") ?(span = Span.dummy) ?label
    ?(secondary = []) ?(children = []) ?fix message =
  { severity; code; message; span; label; secondary; children; fix }

let error ?code ?span ?label ?secondary ?children ?fix message =
  make Error ?code ?span ?label ?secondary ?children ?fix message

let warning ?code ?span ?label ?secondary ?children ?fix message =
  make Warning ?code ?span ?label ?secondary ?children ?fix message

let with_fix d fix = { d with fix = Some fix }
let note ?(code = "N0000") ?span message = make Note ~code ?span message
let help ?(code = "H0000") ?span message = make Help ~code ?span message
let with_label d label = { d with label = Some label }

let with_secondary d span label =
  { d with secondary = d.secondary @ [ (span, label) ] }

let with_child d child = { d with children = d.children @ [ child ] }

let show d =
  let sev =
    match d.severity with
    | Error -> "error"
    | Warning -> "warning"
    | Note -> "note"
    | Help -> "help"
  in
  Printf.sprintf "%s[%s]: %s (%s)" sev d.code d.message (Span.show d.span)

let severity_string = function
  | Error -> "error"
  | Warning -> "warning"
  | Note -> "note"
  | Help -> "help"

(* 1-based line and Unicode-scalar column for a byte offset (D-DIA-1). *)
let line_col source off =
  let off = max 0 (min off (String.length source)) in
  let line = ref 1 and line_start = ref 0 in
  for i = 0 to off - 1 do
    if source.[i] = '\n' then (
      incr line;
      line_start := i + 1)
  done;
  let col = ref 1 in
  for i = !line_start to off - 1 do
    let b = Char.code source.[i] in
    if b land 0xC0 <> 0x80 then incr col
  done;
  (!line, !col, !line_start)

let line_text source line_start =
  let n = String.length source in
  let stop = ref line_start in
  while !stop < n && source.[!stop] <> '\n' do
    incr stop
  done;
  let text = String.sub source line_start (!stop - line_start) in
  let text =
    if String.length text > 0 && text.[String.length text - 1] = '\r' then
      String.sub text 0 (String.length text - 1)
    else text
  in
  (* Tabs expand to 4 spaces for caret alignment (D-DIA-1). *)
  let buf = Buffer.create (String.length text + 8) in
  String.iter
    (fun c ->
      if c = '\t' then Buffer.add_string buf "    " else Buffer.add_char buf c)
    text;
  Buffer.contents buf

let severity_code = function
  | Error -> "1;31"
  | Warning -> "1;33"
  | Note -> "1;36"
  | Help -> "1;32"

let render_human ?(color = false) ~file ~source d =
  let paint code text =
    if color then "\027[" ^ code ^ "m" ^ text ^ "\027[0m" else text
  in
  let sev = paint (severity_code d.severity) (severity_string d.severity) in
  (* Only the severity label and caret carry the severity color; the
     message and snippet stay in the default color, gutter and code are
     muted, notes use a muted accent. *)
  let headline = Printf.sprintf "%s[%s]: %s" sev (paint "2" d.code) d.message in
  if d.span.Span.file_id < 0 then headline
  else
    let line, col, line_start = line_col source d.span.Span.start_off in
    let text = line_text source line_start in
    let gutter = String.length (string_of_int line) in
    let pad = String.make gutter ' ' in
    let caret_len =
      max 1
        (min
           (d.span.Span.end_off - d.span.Span.start_off)
           (max 1 (String.length text - col + 1)))
    in
    (* Column in expanded text: recompute with tab expansion. *)
    let expanded_col =
      let c = ref 1 in
      for
        i = line_start to min (String.length source) d.span.Span.start_off - 1
      do
        if i < String.length source then
          if source.[i] = '\t' then c := !c + 4
          else if Char.code source.[i] land 0xC0 <> 0x80 then incr c
      done;
      !c
    in
    let label_suffix =
      match d.label with
      | Some label -> " " ^ paint (severity_code d.severity) label
      | None -> ""
    in
    let gutter_text text = paint "2" text in
    let secondary_lines =
      List.concat_map
        (fun (span, label) ->
          if span.Span.file_id < 0 then
            [
              Printf.sprintf "%s %s %s: %s" pad (gutter_text "=")
                (paint "36" "note") label;
            ]
          else
            let sline, scol, _ = line_col source span.Span.start_off in
            [
              Printf.sprintf "%s %s %s:%d:%d" pad (gutter_text "-->") file sline
                scol;
              Printf.sprintf "%s %s %s: %s" pad (gutter_text "=")
                (paint "36" "note") label;
            ])
        d.secondary
    in
    let child_lines =
      List.map
        (fun child ->
          Printf.sprintf "%s %s %s: %s" pad (gutter_text "=")
            (paint
               (severity_code child.severity)
               (severity_string child.severity))
            child.message)
        d.children
    in
    String.concat "\n"
      ([
         headline;
         Printf.sprintf "%s %s %s:%d:%d" pad (gutter_text "-->") file line col;
         Printf.sprintf "%s %s" pad (gutter_text "|");
         Printf.sprintf "%s %s %s"
           (gutter_text (string_of_int line))
           (gutter_text "|") text;
         Printf.sprintf "%s %s %s%s%s" pad (gutter_text "|")
           (String.make (expanded_col - 1) ' ')
           (paint (severity_code d.severity) (String.make caret_len '^'))
           label_suffix;
       ]
      @ secondary_lines @ child_lines)

let json_escape s =
  let buf = Buffer.create (String.length s + 8) in
  String.iter
    (fun c ->
      match c with
      | '"' -> Buffer.add_string buf "\\\""
      | '\\' -> Buffer.add_string buf "\\\\"
      | '\n' -> Buffer.add_string buf "\\n"
      | '\r' -> Buffer.add_string buf "\\r"
      | '\t' -> Buffer.add_string buf "\\t"
      | c when Char.code c < 0x20 ->
          Buffer.add_string buf (Printf.sprintf "\\u%04x" (Char.code c))
      | c -> Buffer.add_char buf c)
    s;
  Buffer.contents buf

(* D-DIA-4: one NDJSON object, schema 1. *)
let render_json ~file ~source d =
  let spans =
    if d.span.Span.file_id < 0 then "[]"
    else
      let line, col, _ = line_col source d.span.Span.start_off in
      let eline, ecol, _ = line_col source d.span.Span.end_off in
      let label_json =
        match d.label with
        | Some label -> Printf.sprintf "\"%s\"" (json_escape label)
        | None -> "null"
      in
      let secondary_json =
        List.map
          (fun (span, label) ->
            let sline, scol, _ = line_col source span.Span.start_off in
            let seline, secol, _ = line_col source span.Span.end_off in
            Printf.sprintf
              "{\"file\":\"%s\",\"is_primary\":false,\"start\":%d,\"end\":%d,\"line\":%d,\"column\":%d,\"end_line\":%d,\"end_column\":%d,\"label\":\"%s\"}"
              (json_escape file) span.Span.start_off span.Span.end_off sline
              scol seline secol (json_escape label))
          d.secondary
      in
      Printf.sprintf
        "[{\"file\":\"%s\",\"is_primary\":true,\"start\":%d,\"end\":%d,\"line\":%d,\"column\":%d,\"end_line\":%d,\"end_column\":%d,\"label\":%s}%s]"
        (json_escape file) d.span.Span.start_off d.span.Span.end_off line col
        eline ecol label_json
        (String.concat "" (List.map (fun s -> "," ^ s) secondary_json))
  in
  let children_json =
    String.concat ","
      (List.map
         (fun child ->
           Printf.sprintf
             "{\"severity\":\"%s\",\"code\":\"%s\",\"message\":\"%s\"}"
             (severity_string child.severity)
             child.code
             (json_escape child.message))
         d.children)
  in
  let lint_json =
    match Lint_family.of_code d.code with
    | Some f -> Printf.sprintf "\"%s\"" f.Lint_family.fname
    | None -> "null"
  in
  let fix_json =
    match d.fix with
    | None -> "null"
    | Some fix ->
        let text_json =
          match fix.fix_text with
          | Some text -> Printf.sprintf "\"%s\"" (json_escape text)
          | None -> "null"
        in
        let from_json =
          match fix.fix_from_span with
          | Some span ->
              Printf.sprintf "{\"start\":%d,\"end\":%d}" span.Span.start_off
                span.Span.end_off
          | None -> "null"
        in
        Printf.sprintf
          "{\"title\":\"%s\",\"start\":%d,\"end\":%d,\"replacement\":%s,\"replacement_from\":%s}"
          (json_escape fix.fix_title)
          fix.fix_span.Span.start_off fix.fix_span.Span.end_off text_json
          from_json
  in
  Printf.sprintf
    "{\"schema\":1,\"severity\":\"%s\",\"code\":\"%s\",\"lint\":%s,\"message\":\"%s\",\"spans\":%s,\"children\":[%s],\"fix\":%s}"
    (severity_string d.severity)
    d.code lint_json (json_escape d.message) spans children_json fix_json

(* D-DIA-2 registry: every emitted code has an explain entry. *)
let explain code =
  match List.assoc_opt code Diagnostic_registry.registry with
  | Some text -> Some (Printf.sprintf "%s: %s" code text)
  | None -> None

let known_codes = List.map fst Diagnostic_registry.registry
