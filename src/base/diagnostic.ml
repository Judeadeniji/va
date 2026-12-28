type severity = Error | Warning | Note | Help
type t = { severity : severity; code : string; message : string; span : Span.t }

let error ?(code = "E0000") ?(span = Span.dummy) message =
  { severity = Error; code; message; span }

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

let render_human ~file ~source d =
  let headline =
    Printf.sprintf "%s[%s]: %s" (severity_string d.severity) d.code d.message
  in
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
    String.concat "\n"
      [
        headline;
        Printf.sprintf "%s --> %s:%d:%d" pad file line col;
        Printf.sprintf "%s |" pad;
        Printf.sprintf "%d | %s" line text;
        Printf.sprintf "%s | %s%s" pad
          (String.make (expanded_col - 1) ' ')
          (String.make caret_len '^');
      ]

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
      Printf.sprintf
        "[{\"file\":\"%s\",\"is_primary\":true,\"start\":%d,\"end\":%d,\"line\":%d,\"column\":%d,\"end_line\":%d,\"end_column\":%d,\"label\":null}]"
        (json_escape file) d.span.Span.start_off d.span.Span.end_off line col
        eline ecol
  in
  Printf.sprintf
    "{\"schema\":1,\"severity\":\"%s\",\"code\":\"%s\",\"message\":\"%s\",\"spans\":%s,\"children\":[]}"
    (severity_string d.severity)
    d.code (json_escape d.message) spans

(* D-DIA-2 registry: every emitted code has an explain entry. *)
let registry =
  [
    ("E0000", "generic compiler error");
    ("E0100", "invalid character or token");
    ("E0101", "syntax not part of VA (for example semicolons)");
    ("E0102", "unterminated literal or comment");
    ("E0103", "invalid literal");
    ("E0104", "invalid escape sequence");
    ("E0105", "invalid number literal");
    ("E0106", "invalid character literal");
    ("E0107", "lexer error");
    ("E0108", "unexpected token");
    ("E0109", "expected a declaration or statement");
    ("E0110", "user generics are not supported in v0 (D-TYP-21)");
    ("E0111", "expected an expression");
    ("E0112", "expected end of line after statement (D-SYN-2)");
    ("E0113", "expected a type");
    ("E0115", "removed keyword; use the current spelling");
    ("E0116", "slice const syntax rejected (D-TYP-6)");
    ("E0117", "expected a pattern");
    ("E0118", "expected a name");
    ("E0119", "malformed attribute");
    ("E0120", "malformed declaration");
    ("E0121", "parser recovery error");
    ("E0200", "unresolved name");
    ("E0201", "duplicate definition");
    ("E0202", "module has no such member");
    ("E0203", "name resolution error");
    ("E0300", "type mismatch");
    ("E0301", "not callable or not a value");
    ("E0302", "wrong number of arguments");
    ("E0303", "argument type mismatch");
    ("E0304", "unknown field or variant");
    ("E0305", "invalid operation for this type");
    ("E0306", "literal does not fit in the target type");
    ("E0308", "mismatched types");
    ("E0307", "assignment to immutable or invalid place");
    ("E0310", "error union propagation is invalid here");
    ("E0311", "optional handling is invalid here");
    ("E0312", "switch is not exhaustive or arm is invalid");
    ("E0313", "invalid conversion");
    ("E0314", "recursive or infinite-size type");
    ("E0315", "invalid main signature (D-RUN-1)");
    ("E0316", "duplicate field or variant");
    ("E0317", "invalid intrinsic use");
    ("E0318", "format string validation failed");
    ("E0319", "invalid method or receiver");
    ("E0320", "invalid return");
    ("E0321", "type checking error");
    ("E0400", "unsafe operation outside an unsafe block (D-SAF-12)");
    ("E0500", "possibly uninitialized value (definite initialization)");
    ("E0501", "must-consume value leaked or overwritten");
    ("E0502", "must-consume value used after consumption");
    ("E0503", "unreachable code");
    ("E0510", "frame value escapes its lexical region (D-MEM-14)");
    ("E0511", "stack-linked Backdrop escapes its scope");
    ("E0512", "escape analysis error");
    ("W0503", "unreachable code (warning in debug mode)");
  ]

let explain code =
  match List.assoc_opt code registry with
  | Some text -> Some (Printf.sprintf "%s: %s" code text)
  | None -> None

let known_codes = List.map fst registry
