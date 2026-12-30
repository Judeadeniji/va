(* Ported from tomli's src/tomli/_parser.py (MIT License, Copyright
   (c) 2021 Taneli Hukkinen; see THIRD_PARTY_LICENSES.md): loads,
   create_dict_rule, create_list_rule, and key_value_rule. *)

open Driver_toml_state
open Driver_toml_parse

type date = Driver_toml_state.date = { year : int; month : int; day : int }

type time = Driver_toml_state.time = {
  hour : int;
  minute : int;
  second : int;
  microsecond : int;
}

type datetime = Driver_toml_state.datetime =
  | Offset_datetime of date * time * int
  | Local_datetime of date * time
  | Local_date of date
  | Local_time of time

type value = Driver_toml_state.value =
  | String of string
  | Integer of int64
  | Float of float
  | Bool of bool
  | Datetime of datetime
  | Array of value list
  | Table of table

and table = Driver_toml_state.table = {
  mutable entries : (string * value) list;
  mutable count : int;
  mutable index : (string, value) Hashtbl.t option;
}

type decode_error = Driver_toml_state.decode_error = {
  msg : string;
  doc : string;
  pos : int;
  lineno : int;
  colno : int;
}

let format_error = Driver_toml_state.format_error
let type_name = Driver_toml_state.type_name
let find = Driver_toml_state.find
let char_at src pos = if pos < String.length src then Some src.[pos] else None

let starts_with_at src pos prefix =
  let len = String.length prefix in
  if pos + len > String.length src then false
  else
    let rec go i = i = len || (src.[pos + i] = prefix.[i] && go (i + 1)) in
    go 0

let create_dict_rule src pos out =
  let pos = skip_chars src (pos + 1) toml_ws in
  let pos, key = parse_key src pos in
  if flags_is out.flags key explicit_nest || flags_is out.flags key frozen then
    raise_error
      (Printf.sprintf "Cannot declare %s twice" (key_repr key))
      src pos;
  flags_set out.flags key explicit_nest ~recursive:false;
  let nest =
    match get_or_create_nest out.data key ~access_lists:true with
    | Ok nest -> nest
    | Error _ -> raise_error "Cannot overwrite a value" src pos
  in
  if not (starts_with_at src pos "]") then
    raise_error "Expected ']' at the end of a table declaration" src pos;
  (pos + 1, key, nest)

let create_list_rule src pos out =
  let pos = skip_chars src (pos + 2) toml_ws in
  let pos, key = parse_key src pos in
  if flags_is out.flags key frozen then
    raise_error
      (Printf.sprintf "Cannot mutate immutable namespace %s" (key_repr key))
      src pos;
  (* Free the namespace now that it points to another empty list item... *)
  flags_unset_all out.flags key;
  (* ...but this key precisely is still prohibited from table declaration *)
  flags_set out.flags key explicit_nest ~recursive:false;
  (match append_nest_to_list out.data key with
  | Ok () -> ()
  | Error _ -> raise_error "Cannot overwrite a value" src pos);
  if not (starts_with_at src pos "]]") then
    raise_error "Expected ']]' at the end of an array declaration" src pos;
  let nest =
    match get_or_create_nest out.data key ~access_lists:true with
    | Ok nest -> nest
    | Error _ -> raise_error "Cannot overwrite a value" src pos
  in
  (pos + 2, key, nest)

let key_value_rule src pos out header header_nest =
  let pos, key, value = parse_key_value_pair src pos 0 in
  let key_parent, key_stem =
    match List.rev key with
    | stem :: rest -> (List.rev rest, stem)
    | [] -> assert false
  in
  let abs_key_parent = header @ key_parent in
  (* Dotted-key containers in the relative path may not redefine an
     existing table, and cannot be opened later. *)
  let rec check_relative prefix = function
    | [] | [ _ ] -> ()
    | part :: rest ->
        let cont_key = prefix @ [ part ] in
        if flags_is out.flags cont_key explicit_nest then
          raise_error
            (Printf.sprintf "Cannot redefine namespace %s" (key_repr cont_key))
            src pos;
        flags_add_pending out.flags cont_key explicit_nest;
        check_relative cont_key rest
  in
  check_relative header key;
  if flags_is out.flags abs_key_parent frozen then
    raise_error
      (Printf.sprintf "Cannot mutate immutable namespace %s"
         (key_repr abs_key_parent))
      src pos;
  let nest =
    match get_or_create_nest_from header_nest key_parent ~access_lists:true with
    | Ok nest -> nest
    | Error _ -> raise_error "Cannot overwrite a value" src pos
  in
  if table_mem nest key_stem then raise_error "Cannot overwrite a value" src pos;
  (* Mark inline table and array namespaces recursively immutable *)
  (match value with
  | Table _ | Array _ ->
      flags_set out.flags (header @ key) frozen ~recursive:true
  | _ -> ());
  table_add nest key_stem value;
  pos

(* Returns whether the document contains CR, so [loads] can skip
   the CRLF conversion scan when there is none. *)
(* tomli's load() decodes the file as UTF-8 before parsing; loads()
   takes an already-decoded string. This port takes bytes, so it
   validates UTF-8 itself and reports the first invalid byte. *)
let validate_utf8 src =
  let len = String.length src in
  let has_cr = ref false in
  let rec go i =
    if i < len then
      if src.[i] < '\x80' then (
        if src.[i] = '\r' then has_cr := true;
        go (i + 1))
      else
        let c = Char.code src.[i] in
        let width, min_value =
          if c < 0x80 then (1, 0)
          else if c >= 0xc2 && c <= 0xdf then (2, 0x80)
          else if c >= 0xe0 && c <= 0xef then (3, 0x800)
          else if c >= 0xf0 && c <= 0xf4 then (4, 0x10000)
          else (0, 0)
        in
        if width = 0 || i + width > len then
          raise_error "Invalid UTF-8 in TOML document" src i
        else
          let rec cont j value =
            if j = width then value
            else
              let cc = Char.code src.[i + j] in
              if cc < 0x80 || cc > 0xbf then
                raise_error "Invalid UTF-8 in TOML document" src (i + j)
              else cont (j + 1) ((value lsl 6) lor (cc land 0x3f))
          in
          let value = cont 1 (c land (0x7f lsr width)) in
          if
            value < min_value
            || (not (value <= 0x10ffff))
            || (value >= 0xd800 && value <= 0xdfff)
          then raise_error "Invalid UTF-8 in TOML document" src i
          else go (i + width)
  in
  go 0;
  !has_cr

let loads text =
  try
    let has_cr = validate_utf8 text in
    (* The spec allows converting "\r\n" to "\n", even in string
       literals. Let's do so to simplify parsing. *)
    let src =
      if not has_cr then text
      else
        let buf = Buffer.create (String.length text) in
        let len = String.length text in
        let rec go start i =
          if i >= len then Buffer.add_substring buf text start (len - start)
          else if text.[i] = '\r' && i + 1 < len && text.[i + 1] = '\n' then (
            Buffer.add_substring buf text start (i - start);
            Buffer.add_char buf '\n';
            go (i + 2) (i + 2))
          else go start (i + 1)
        in
        go 0 0;
        Buffer.contents buf
    in
    let out = make_output () in
    (* Parse one statement at a time *)
    let rec loop pos header header_nest =
      let pos = skip_chars src pos toml_ws in
      match char_at src pos with
      | None ->
          finalize out.data;
          out.data.dict
      | Some '\n' -> loop (pos + 1) header header_nest
      | Some c -> (
          let pos, header, header_nest =
            if key_initial_chars c then
              let pos = key_value_rule src pos out header header_nest in
              (skip_chars src pos toml_ws, header, header_nest)
            else if c = '[' then (
              flags_finalize_pending out.flags;
              let pos, header, header_nest =
                if char_at src (pos + 1) = Some '[' then
                  create_list_rule src pos out
                else create_dict_rule src pos out
              in
              (skip_chars src pos toml_ws, header, header_nest))
            else if c <> '#' then raise_error "Invalid statement" src pos
            else (pos, header, header_nest)
          in
          let pos = skip_comment src pos in
          match char_at src pos with
          | None ->
              finalize out.data;
              out.data.dict
          | Some '\n' -> loop (pos + 1) header header_nest
          | Some _ ->
              raise_error
                "Expected newline or end of document after a statement" src pos)
    in
    Ok (loop 0 [] out.data.dict)
  with Decode_error e -> Error e
