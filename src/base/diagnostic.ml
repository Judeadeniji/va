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
let registry =
  [
    ( "E0000",
      "Something is wrong with this code. The message above says what to \
       change." );
    ( "E0100",
      "This character cannot appear here. Remove it, or check for a typo." );
    ( "E0101",
      "This is not VA syntax. The message above shows the VA spelling to use \
       instead." );
    ( "E0102",
      "This string or comment is never closed. Add the closing quote or \
       comment marker." );
    ( "E0103",
      "This literal is not written correctly. Check its spelling against the \
       examples in the message above." );
    ( "E0104",
      "This escape sequence is not recognised. Common escapes are backslash-n \
       for newline, backslash-t for tab, and backslash-backslash for a \
       backslash." );
    ( "E0105",
      "This number is not written correctly. Remove stray letters, or check \
       the base prefix (0x, 0o, 0b)." );
    ( "E0106",
      "A character literal holds exactly one character, for example 'a'. Use a \
       string with double quotes for longer text." );
    ( "E0107",
      "The compiler could not read this part of the file. Check for stray \
       characters or an unclosed string or comment." );
    ( "E0108",
      "Something else was expected here. The message above says what belongs \
       in this spot." );
    ( "E0109",
      "A declaration or statement was expected here, for example `fn main() { \
       ... }` or `const x = 42`." );
    ( "E0110",
      "Generic types like `Box<T>` are not supported. Use a type function \
       instead, for example `fn Box(T: type): type` returning a struct, then \
       `const IntBox = Box(i32)`." );
    ( "E0322",
      "This type function or compile-time value is not valid. The message \
       above shows the supported form, for example `fn List(T: type): type` \
       with no `comptime` keyword, because a `type` is always known at compile \
       time." );
    ( "E0111",
      "An expression was expected here, for example a value like `42`, a name, \
       or a call like `f(x)`." );
    ( "E0112",
      "Statements end at the newline. Put the next statement on its own line; \
       VA does not use semicolons." );
    ( "E0113",
      "Only declarations belong at the top level of a file. Move statements \
       inside a function, for example `fn main() { ... }`." );
    ( "E0115",
      "That keyword is not VA syntax. The message above shows what to write \
       instead." );
    ( "E0116",
      "A slice type is `[]T` for a mutable view or `[]const T` for a read-only \
       view. A `[]T` can be passed where `[]const T` is expected, never the \
       other way round." );
    ( "E0117",
      "A pattern was expected here, for example a name, `_`, or `Shape.Circle` \
       in a switch arm." );
    ( "E0118",
      "A name was expected here. Names start with a letter or underscore and \
       contain letters, digits, and underscores." );
    ( "E0119",
      "This attribute is not written correctly. Attributes look like `#[name]` \
       or `#[name(argument)]` before a declaration." );
    ( "E0120",
      "This declaration is not written correctly. The message above points at \
       the part to fix." );
    ( "E0121",
      "The compiler could not make sense of this code and skipped ahead. Fix \
       the first error reported in this area; later ones may disappear." );
    ( "E0200",
      "This name is not defined here. Check the spelling, or declare it before \
       this point." );
    ( "E0201",
      "This name is already defined. Rename one of them, or remove the \
       duplicate." );
    ( "E0202",
      "That module has no member with this name. Check the spelling against \
       what the module declares with `pub`." );
    ( "E0203",
      "This name cannot be used here. The message above explains why and what \
       to write instead." );
    ( "E0300",
      "These types do not match. The message above shows the expected and \
       actual types; convert explicitly, for example `i64(x)`, if that is what \
       you meant." );
    ( "E0301",
      "This value cannot be called or used that way. Check that it is a \
       function, and that you are not calling a plain value." );
    ( "E0302",
      "Wrong number of arguments. Compare the call with the function \
       declaration and add or remove arguments to match." );
    ( "E0303",
      "An argument has the wrong type. The message above shows what was \
       expected; convert it explicitly if needed, for example `i64(x)`." );
    ( "E0304",
      "This field or variant does not exist. Check the spelling against the \
       type declaration." );
    ( "E0305",
      "This operation does not work on this type. The message above says which \
       types it works on." );
    ( "E0306",
      "This number is too large or too small for its type. Use a wider type, \
       for example `i64` instead of `i32`, or a smaller value." );
    ( "E0308",
      "These types do not match. The message above shows the expected and \
       actual types; convert explicitly if that is what you meant." );
    ( "E0307",
      "You cannot assign to this. Only `var` bindings, fields of mutable \
       values, and elements of mutable slices can be assigned to." );
    ( "E0310",
      "The `?` operator only works on a value that can fail, inside a function \
       that can return that same error. Check both sides." );
    ( "E0311",
      "This optional value may be `null`. Handle both cases, for example with \
       `if (x) |value| { ... }` or a fallback `x || default`." );
    ( "E0312",
      "This switch does not cover every case, or an arm is wrong. Add the \
       missing arms named above, or an `else` arm." );
    ( "E0313",
      "This conversion is not allowed. The message above says which \
       conversions exist between these types." );
    ( "E0314",
      "This type contains itself by value, so it would need infinite space. \
       Break the cycle with a pointer `*T` or a slice `[]T`." );
    ( "E0315",
      "This control flow is not allowed here. The message above says where \
       `return`, `break`, and `continue` may appear, and what `main` must look \
       like." );
    ( "E0316",
      "This name appears twice in the same declaration. Remove or rename the \
       duplicate." );
    ( "E0317",
      "This compiler intrinsic is used incorrectly. The message above shows \
       the correct form, for example `@size_of(i32)`." );
    ( "E0318",
      "This format string does not match its arguments. Check that every \
       placeholder has a matching argument of a compatible type." );
    ( "E0319",
      "This method call does not work. Check the receiver type and that a \
       function with that name takes it as the first parameter." );
    ( "E0320",
      "This return value does not match what the function promises to return. \
       Change the value or the declared return type." );
    ( "E0321",
      "This code does not type-check. The message above explains the mismatch \
       and how to fix it." );
    ( "E0400",
      "This operation is unsafe, so it is only allowed inside an `unsafe { ... \
       }` block. Wrap it if you have checked it is safe, or use a safe \
       alternative." );
    ( "E0500",
      "This value might be read before it is set on some path. Give it a \
       starting value, for example `var x: i32 = 0`." );
    ( "E0501",
      "This handle must be finished with exactly once, for example by calling \
       `join()` or `close()`. It is currently dropped, overwritten, or stored \
       where it can be forgotten." );
    ( "E0502",
      "This handle was already finished with, so it cannot be used again. Keep \
       a copy of the result instead." );
    ( "E0503",
      "This code can never run because control flow never reaches it. Remove \
       it, or fix the condition or return above it." );
    ( "E0510",
      "This value points into the current function call, so it would dangle \
       after the function returns. Return a copy, or allocate it with an \
       allocator that outlives the call." );
    ( "E0511",
      "A backdrop.Backdrop view is frame-bound: it may live in a local, be \
       passed down to callees, and be handed to thread.scope children, but it \
       cannot be returned, stored, captured, or sent to another thread. Store \
       and send a backdrop.OwnedBackdrop instead, and derive the view with \
       owned.backdrop() where it is used." );
    ( "E0512",
      "This value would outlive the storage it points into. Return a copy, or \
       allocate it somewhere that lives longer." );
    ( "E0513",
      "This needs a hosted runtime (an operating system underneath), so \
       it        cannot be used in a freestanding build. Remove the hosted \
       import, or        drop `--freestanding`." );
    ( "E0514",
      "This value cannot cross to another thread in safe code, because        \
       another thread could write the storage behind it at the same        \
       time. Copy the data into the child, share it through a        \
       synchronized type, or wrap the spawn in an unsafe block if you        \
       have arranged the synchronization yourself." );
    ( "E0515",
      "This value is not allowed in a synchronization primitive here,        \
       because mutable storage would be reachable from it across \
       threads.        Copy plain data in, or restructure so no mutable \
       storage is        reachable from the value." );
    ( "E0516",
      "This method breaks a #[synchronized] type: the compiler cannot        \
       prove every operation reachable in safe code is internally        \
       synchronized, so the type cannot cross threads until the method        \
       is fixed. Keep fields private, return no pointer, slice, or        \
       reference into internal state, and touch shared state only        \
       through synchronized operations." );
    ( "E0517",
      "This container cannot preserve the obligation to finish each handle it \
       holds exactly once, so a handle inside it could be forgotten or copied \
       out and finished twice. Keep each handle in its own named binding, or \
       in a struct or tuple with a named field for each handle, and finish \
       each one explicitly." );
    ( "E0518",
      "This handle cannot be stored or moved there yet, because the obligation \
       to finish it exactly once could be lost: it could be forgotten, left \
       queued or unclosed when an operation fails, or copied out and finished \
       twice. Keep it in its own named binding on this thread, extract it \
       immediately with `?` or `switch`, and finish it explicitly." );
    ( "W0503",
      "This code can never run because control flow never reaches it. Remove \
       it, or fix the condition or return above it." );
    ( "W0002",
      "This is marked deprecated, meaning it still works but should not be \
       used in new code. Follow the replacement named in the warning, or add \
       #[allow(deprecated)] above the function if you must keep using it." );
    ( "W0004",
      "This assigned value is overwritten before anything reads it. \
       Remove        the assignment, or read the value before replacing it." );
    ( "W0005",
      "This condition always has the same outcome, or an earlier check        \
       already settled it. Remove the redundant check or fix the condition." );
    ( "W0006",
      "This binding shadows an outer binding with the same name, so \
       reads        below refer to the inner one. Rename one of them." );
    ( "W0007",
      "These branches do exactly the same thing, so the choice between        \
       them has no effect. Merge them or fix one branch." );
    ( "W0008",
      "This switch arm can never match because an earlier arm covers \
       every        value it matches. Remove it or narrow the earlier arm." );
    ( "W0009",
      "Assigning a variable to itself does nothing. Remove the assignment." );
    ( "W0010",
      "Nothing in this loop body can change the condition or leave the        \
       loop, so it either never runs or never ends. Change the \
       condition        variable, or add a break." );
    ( "W0011",
      "A defer inside a loop registers another deferred call on every        \
       iteration, and all of them run when the function returns. Move \
       it        out of the loop if that is not intended." );
    ( "W0012",
      "This cast converts a value to the type it already has, so it does \
       nothing. Remove the cast and use the value directly, or fix the type if \
       a conversion was intended." );
    ( "W0003",
      "This method uses the old name-prefixed definition. Define it        \
       owner-qualified, for example `pub fn Owner.method(self: Owner)`, \
       or        run `va fix` for an unambiguous conversion." );
    ( "W0013",
      "This name does not follow the naming conventions this package \
       opted        into: snake_case for functions, variables, parameters, and \
       fields,        CamelCase for types and variants, SCREAMING_SNAKE_CASE \
       for constants.        Rename it, or allow the naming lint for this \
       declaration." );
    ( "W0014",
      "This #[allow(...)] suppresses nothing, so it only hides future        \
       warnings. Remove it, or fix the name it was meant to allow." );
    ( "E0323",
      "This #[allow(...)] names a warning family that does not exist, so \
       it        would suppress nothing. Check the spelling against the family \
       names        in the message above." );
    ( "W0001",
      "This is declared but never used. Remove it, or rename it with a leading \
       underscore like `_x` if it is intentional." );
  ]

let explain code =
  match List.assoc_opt code registry with
  | Some text -> Some (Printf.sprintf "%s: %s" code text)
  | None -> None

let known_codes = List.map fst registry
