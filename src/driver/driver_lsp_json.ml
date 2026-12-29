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
    while
      !i < n && (s.[!i] = ' ' || s.[!i] = '\t' || s.[!i] = '\n' || s.[!i] = '\r')
    do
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
              | Some c when c >= 0xD800 && c < 0xDC00 -> (
                  (* High surrogate: combine with a following \uXXXX low
                     surrogate, as UTF-16 clients send astral characters
                     that way. A lone surrogate becomes U+FFFD. *)
                  let combined =
                    if !i + 10 < n && s.[!i + 5] = '\\' && s.[!i + 6] = 'u' then
                      match
                        int_of_string_opt ("0x" ^ String.sub s (!i + 7) 4)
                      with
                      | Some lo when lo >= 0xDC00 && lo < 0xE000 ->
                          Some (0x10000 + ((c - 0xD800) lsl 10) + (lo - 0xDC00))
                      | _ -> None
                    else None
                  in
                  match combined with
                  | Some cp ->
                      Buffer.add_utf_8_uchar buf (Uchar.of_int cp);
                      i := !i + 6
                  | None -> Buffer.add_utf_8_uchar buf (Uchar.of_int 0xFFFD))
              | Some c when c >= 0xDC00 && c < 0xE000 ->
                  Buffer.add_utf_8_uchar buf (Uchar.of_int 0xFFFD)
              | Some c when c < 128 -> Buffer.add_char buf (Char.chr c)
              | Some c -> Buffer.add_utf_8_uchar buf (Uchar.of_int c)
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
    | _ -> (
        let start = !i in
        while
          !i < n
          &&
          let c = s.[!i] in
          (c >= '0' && c <= '9')
          || c = '-' || c = '+' || c = '.' || c = 'e' || c = 'E'
        do
          incr i
        done;
        if !i = start then raise Json_fail;
        match float_of_string_opt (String.sub s start (!i - start)) with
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
