(* Ported from tomli's src/tomli/_parser.py (MIT License, Copyright
   (c) 2021 Taneli Hukkinen; see THIRD_PARTY_LICENSES.md): constants,
   skip_* helpers, and the parse_* functions. Error messages and
   positions match tomli's. *)

open Driver_toml_state

let max_inline_nesting = 400
let max_key_parts = 1000
let ascii_ctrl c = c < '\x20' || c = '\x7f'
let illegal_basic_str_chars c = ascii_ctrl c && c <> '\t'
let illegal_multiline_basic_str_chars c = ascii_ctrl c && c <> '\t' && c <> '\n'
let illegal_literal_str_chars = illegal_basic_str_chars
let illegal_multiline_literal_str_chars = illegal_multiline_basic_str_chars
let illegal_comment_chars = illegal_basic_str_chars
let toml_ws c = c = ' ' || c = '\t'
let toml_ws_and_newline c = toml_ws c || c = '\n'

let bare_key_chars c =
  (c >= 'a' && c <= 'z')
  || (c >= 'A' && c <= 'Z')
  || (c >= '0' && c <= '9')
  || c = '-' || c = '_'

let key_initial_chars c = bare_key_chars c || c = '"' || c = '\''

let hexdigit_chars c =
  (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F') || (c >= '0' && c <= '9')

let basic_str_escape_replacements =
  [
    ("\\b", "\x08");
    ("\\t", "\x09");
    ("\\n", "\x0a");
    ("\\f", "\x0c");
    ("\\r", "\x0d");
    ("\\e", "\x1b");
    ("\\\"", "\"");
    ("\\\\", "\\");
  ]

let char_at src pos = if pos < String.length src then Some src.[pos] else None

let starts_with_at src pos prefix =
  let len = String.length prefix in
  pos + len <= String.length src && String.sub src pos len = prefix

let skip_chars src pos chars =
  let rec go pos =
    match char_at src pos with Some c when chars c -> go (pos + 1) | _ -> pos
  in
  go pos

let skip_until src pos expect ~error_on ~error_on_eof =
  let expect_len = String.length expect in
  let rec find i =
    if i + expect_len > String.length src then None
    else if String.sub src i expect_len = expect then Some i
    else find (i + 1)
  in
  let new_pos =
    match find pos with
    | Some i -> i
    | None ->
        if error_on_eof then
          raise_error
            (Printf.sprintf "Expected %S" expect)
            src (String.length src)
        else String.length src
  in
  let rec check i =
    if i < new_pos then
      if error_on src.[i] then
        raise_error (Printf.sprintf "Found invalid character %C" src.[i]) src i
      else check (i + 1)
  in
  check pos;
  new_pos

let skip_comment src pos =
  if char_at src pos = Some '#' then
    skip_until src (pos + 1) "\n" ~error_on:illegal_comment_chars
      ~error_on_eof:false
  else pos

let skip_comments_and_array_ws src pos =
  let rec go pos =
    let pos_before_skip = pos in
    let pos = skip_chars src pos toml_ws_and_newline in
    let pos = skip_comment src pos in
    if pos = pos_before_skip then pos else go pos
  in
  go pos

let is_unicode_scalar_value codepoint =
  (0 <= codepoint && codepoint <= 55295)
  || (57344 <= codepoint && codepoint <= 1114111)

let utf8_encode codepoint =
  let buf = Buffer.create 4 in
  Buffer.add_utf_8_uchar buf (Uchar.of_int codepoint);
  Buffer.contents buf

let parse_hex_char src pos hex_len =
  if
    pos + hex_len > String.length src
    || not (String.for_all hexdigit_chars (String.sub src pos hex_len))
  then raise_error "Invalid hex value" src pos;
  let hex_int = int_of_string ("0x" ^ String.sub src pos hex_len) in
  let pos = pos + hex_len in
  if not (is_unicode_scalar_value hex_int) then
    raise_error "Escaped character is not a Unicode scalar value" src pos;
  (pos, utf8_encode hex_int)

let parse_basic_str_escape src pos ~multiline =
  let escape_id =
    if pos + 2 <= String.length src then String.sub src pos 2 else ""
  in
  let pos = pos + 2 in
  if multiline && List.mem escape_id [ "\\ "; "\\\t"; "\\\n" ] then
    let pos =
      if escape_id <> "\\\n" then
        let pos = skip_chars src pos toml_ws in
        match char_at src pos with
        | None -> pos
        | Some '\n' -> pos + 1
        | Some _ -> raise_error "Unescaped '\\' in a string" src pos
      else pos
    in
    if pos >= String.length src && escape_id <> "\\\n" then (pos, "")
    else (skip_chars src pos toml_ws_and_newline, "")
  else if escape_id = "\\x" then parse_hex_char src pos 2
  else if escape_id = "\\u" then parse_hex_char src pos 4
  else if escape_id = "\\U" then parse_hex_char src pos 8
  else
    match List.assoc_opt escape_id basic_str_escape_replacements with
    | Some replacement -> (pos, replacement)
    | None -> raise_error "Unescaped '\\' in a string" src pos

let parse_basic_str src pos ~multiline =
  let error_on =
    if multiline then illegal_multiline_basic_str_chars
    else illegal_basic_str_chars
  in
  let result = Buffer.create 64 in
  let rec go pos start_pos =
    match char_at src pos with
    | None -> raise_error "Unterminated string" src pos
    | Some '"' ->
        if not multiline then (
          Buffer.add_substring result src start_pos (pos - start_pos);
          (pos + 1, Buffer.contents result))
        else if starts_with_at src pos "\"\"\"" then (
          Buffer.add_substring result src start_pos (pos - start_pos);
          (pos + 3, Buffer.contents result))
        else go (pos + 1) start_pos
    | Some '\\' ->
        Buffer.add_substring result src start_pos (pos - start_pos);
        let pos, parsed_escape = parse_basic_str_escape src pos ~multiline in
        Buffer.add_string result parsed_escape;
        go pos pos
    | Some c when error_on c ->
        raise_error (Printf.sprintf "Illegal character %C" c) src pos
    | Some _ -> go (pos + 1) start_pos
  in
  go pos pos

let parse_one_line_basic_str src pos =
  parse_basic_str src (pos + 1) ~multiline:false

let parse_literal_str src pos =
  let start_pos = pos + 1 in
  let pos =
    skip_until src start_pos "'" ~error_on:illegal_literal_str_chars
      ~error_on_eof:true
  in
  (pos + 1, String.sub src start_pos (pos - start_pos))

let parse_multiline_str src pos ~literal =
  let pos = pos + 3 in
  let pos = if starts_with_at src pos "\n" then pos + 1 else pos in
  let delim, pos, result =
    if literal then
      let end_pos =
        skip_until src pos "'''" ~error_on:illegal_multiline_literal_str_chars
          ~error_on_eof:true
      in
      ('\'', end_pos + 3, String.sub src pos (end_pos - pos))
    else
      let pos, result = parse_basic_str src pos ~multiline:true in
      ('"', pos, result)
  in
  (* Add at maximum two extra apostrophes/quotes if the end sequence
     is 4 or 5 chars long instead of just 3. *)
  if not (starts_with_at src pos (String.make 1 delim)) then (pos, result)
  else if not (starts_with_at src (pos + 1) (String.make 1 delim)) then
    (pos + 1, result ^ String.make 1 delim)
  else (pos + 2, result ^ String.make 2 delim)

let parse_key_part src pos =
  match char_at src pos with
  | Some c when bare_key_chars c ->
      let end_pos = skip_chars src pos bare_key_chars in
      (end_pos, String.sub src pos (end_pos - pos))
  | Some '\'' -> parse_literal_str src pos
  | Some '"' -> parse_one_line_basic_str src pos
  | _ -> raise_error "Invalid initial character for a key part" src pos

let parse_key src pos =
  let pos, key_part = parse_key_part src pos in
  let rec go pos key_rev count =
    let pos = skip_chars src pos toml_ws in
    if char_at src pos <> Some '.' then (pos, List.rev key_rev)
    else
      let pos = skip_chars src (pos + 1) toml_ws in
      let pos, key_part = parse_key_part src pos in
      let key_rev = key_part :: key_rev in
      if count + 1 > max_key_parts then
        raise_error
          (Printf.sprintf "TOML key has more than the allowed %d parts"
             max_key_parts)
          src pos;
      go pos key_rev (count + 1)
  in
  go pos [ key_part ] 1

let rec parse_value src pos nest_lvl =
  if nest_lvl > max_inline_nesting then
    raise_error
      (Printf.sprintf
         "TOML inline arrays/tables are nested more than the allowed %d levels"
         max_inline_nesting)
      src pos;
  match char_at src pos with
  | Some '"' ->
      if starts_with_at src pos "\"\"\"" then
        let pos, text = parse_multiline_str src pos ~literal:false in
        (pos, String text)
      else
        let pos, text = parse_one_line_basic_str src pos in
        (pos, String text)
  | Some '\'' ->
      if starts_with_at src pos "'''" then
        let pos, text = parse_multiline_str src pos ~literal:true in
        (pos, String text)
      else
        let pos, text = parse_literal_str src pos in
        (pos, String text)
  | Some 't' when starts_with_at src pos "true" -> (pos + 4, Bool true)
  | Some 'f' when starts_with_at src pos "false" -> (pos + 5, Bool false)
  | Some '[' -> parse_array src pos nest_lvl
  | Some '{' -> parse_inline_table src pos nest_lvl
  | _ -> (
      match Driver_toml_re.match_datetime src pos with
      | Some m -> (
          match Driver_toml_re.match_to_datetime m with
          | Ok datetime -> (m.datetime_end, Datetime datetime)
          | Error _ -> raise_error "Invalid date or datetime" src pos)
      | None -> (
          match Driver_toml_re.match_localtime src pos with
          | Some m ->
              (m.time_end, Datetime (Driver_toml_re.match_to_localtime m))
          | None -> (
              match Driver_toml_re.match_number src pos with
              | Some m -> (
                  match Driver_toml_re.match_to_number src pos m with
                  | Ok value -> (m.number_end, value)
                  | Error msg -> raise_error msg src pos)
              | None ->
                  let first_three =
                    if pos + 3 <= String.length src then String.sub src pos 3
                    else ""
                  in
                  if first_three = "inf" then (pos + 3, Float infinity)
                  else if first_three = "nan" then (pos + 3, Float nan)
                  else
                    let first_four =
                      if pos + 4 <= String.length src then String.sub src pos 4
                      else ""
                    in
                    if first_four = "-inf" then (pos + 4, Float neg_infinity)
                    else if first_four = "+inf" then (pos + 4, Float infinity)
                    else if first_four = "-nan" || first_four = "+nan" then
                      (pos + 4, Float nan)
                    else raise_error "Invalid value" src pos)))

and parse_array src pos nest_lvl =
  let pos = skip_comments_and_array_ws src (pos + 1) in
  if starts_with_at src pos "]" then (pos + 1, Array [])
  else
    let rec go pos array_rev =
      let pos, value = parse_value src pos (nest_lvl + 1) in
      let array_rev = value :: array_rev in
      let pos = skip_comments_and_array_ws src pos in
      match char_at src pos with
      | Some ']' -> (pos + 1, Array (List.rev array_rev))
      | Some ',' ->
          let pos = skip_comments_and_array_ws src (pos + 1) in
          if starts_with_at src pos "]" then
            (pos + 1, Array (List.rev array_rev))
          else go pos array_rev
      | _ -> raise_error "Unclosed array" src pos
    in
    go pos []

and parse_inline_table src pos nest_lvl =
  let nested_dict = make_nested_dict () in
  let flags = make_flags () in
  let pos = skip_comments_and_array_ws src (pos + 1) in
  if starts_with_at src pos "}" then (pos + 1, Table nested_dict.dict)
  else
    let rec go pos =
      let pos, key, value = parse_key_value_pair src pos nest_lvl in
      let key_parent, key_stem =
        match List.rev key with
        | stem :: rest -> (List.rev rest, stem)
        | [] -> assert false
      in
      if flags_is flags key frozen then
        raise_error
          (Printf.sprintf "Cannot mutate immutable namespace (%s)"
             (key_repr key))
          src pos;
      let nest =
        match get_or_create_nest nested_dict key_parent ~access_lists:false with
        | Ok nest -> nest
        | Error _ -> raise_error "Cannot overwrite a value" src pos
      in
      if table_mem nest key_stem then
        raise_error
          (Printf.sprintf "Duplicate inline table key %S" key_stem)
          src pos;
      table_add nest key_stem value;
      let pos = skip_comments_and_array_ws src pos in
      match char_at src pos with
      | Some '}' -> (pos + 1, Table nested_dict.dict)
      | Some ',' ->
          let pos = skip_comments_and_array_ws src (pos + 1) in
          if starts_with_at src pos "}" then (pos + 1, Table nested_dict.dict)
          else (
            (match value with
            | Table _ | Array _ -> flags_set flags key frozen ~recursive:true
            | _ -> ());
            go pos)
      | _ -> raise_error "Unclosed inline table" src pos
    in
    go pos

and parse_key_value_pair src pos nest_lvl =
  let pos, key = parse_key src pos in
  if char_at src pos <> Some '=' then
    raise_error "Expected '=' after a key in a key/value pair" src pos;
  let pos = skip_chars src (pos + 1) toml_ws in
  let pos, value = parse_value src pos nest_lvl in
  (pos, key, value)
