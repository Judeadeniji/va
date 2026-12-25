let err ~code source start end_off msg =
  let len = String.length source in
  let end_off = min len (max start end_off) in
  Error
    (Va_base.Diagnostic.error ~code ~span:(Va_base.Span.make start end_off) msg)

let is_digit c = c >= '0' && c <= '9'

let is_hex c =
  is_digit c || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')

let hex_digit c =
  if is_digit c then Some (Char.code c - Char.code '0')
  else if c >= 'a' && c <= 'f' then Some (10 + Char.code c - Char.code 'a')
  else if c >= 'A' && c <= 'F' then Some (10 + Char.code c - Char.code 'A')
  else None

let is_octal c = c >= '0' && c <= '7'
let is_binary c = c = '0' || c = '1'
let is_ident_start c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c = '_'

let is_alnum c =
  is_digit c
  || (c >= 'a' && c <= 'z')
  || (c >= 'A' && c <= 'Z')
  || c = '_'

let valid_scalar cp =
  cp >= 0 && cp <= 0x10FFFF && not (cp >= 0xD800 && cp <= 0xDFFF)

let advance_scalar source i =
  let b = Char.code source.[i] in
  if b < 0x80 then i + 1
  else
    let _, width = Lexer_utf8.scalar_at source i in
    i + width

let normalize_newlines s =
  let len = String.length s in
  let buf = Buffer.create len in
  let rec go i =
    if i < len then
      if s.[i] = '\r' && i + 1 < len && s.[i + 1] = '\n' then (
        Buffer.add_char buf '\n';
        go (i + 2))
      else (
        Buffer.add_char buf s.[i];
        go (i + 1))
  in
  go 0;
  Buffer.contents buf

let validate_escape source slash ~in_char =
  let len = String.length source in
  if slash + 1 >= len then
    err ~code:"E0104" source slash (slash + 1) "unterminated escape sequence"
  else
    match source.[slash + 1] with
    | 'n' | 't' | '\\' | '"' | '0' -> Ok (slash + 2)
    | '\'' ->
        if in_char then Ok (slash + 2)
        else
          err ~code:"E0104" source slash (slash + 2)
            "invalid escape sequence \\'"
    | 'x' ->
        if slash + 3 < len then
          match (hex_digit source.[slash + 2], hex_digit source.[slash + 3]) with
          | Some _, Some _ -> Ok (slash + 4)
          | _ ->
              err ~code:"E0104" source slash (slash + 4)
                "invalid hexadecimal escape sequence"
        else
          err ~code:"E0104" source slash (slash + 2)
            "incomplete hexadecimal escape sequence"
    | 'u' ->
        if slash + 2 >= len || source.[slash + 2] <> '{' then
          err ~code:"E0104" source slash (slash + 2)
            "expected '{' after \\u"
        else
          let digits_start = slash + 3 in
          let rec find_close i =
            if i >= len then
              err ~code:"E0104" source slash (slash + 2)
                "unterminated Unicode escape sequence"
            else if source.[i] = '}' then
              let count = i - digits_start in
              if count < 1 || count > 6 then
                err ~code:"E0104" source slash (i + 1)
                  "Unicode escape requires 1 to 6 hexadecimal digits"
              else
                let rec value j acc =
                  if j = i then Some acc
                  else
                    match hex_digit source.[j] with
                    | None -> None
                    | Some d -> value (j + 1) ((acc lsl 4) lor d)
                in
                match value digits_start 0 with
                | Some cp when valid_scalar cp -> Ok (i + 1)
                | _ ->
                    err ~code:"E0104" source slash (i + 1)
                      "Unicode escape is not a valid scalar value"
            else if hex_digit source.[i] <> None then find_close (i + 1)
            else
              err ~code:"E0104" source slash (i + 1)
                "invalid digit in Unicode escape"
          in
          find_close digits_start
    | c ->
        err ~code:"E0104" source slash (slash + 2)
          (Printf.sprintf "invalid escape sequence \\%c" c)

let scan_string source start =
  let len = String.length source in
  let rec go i =
    if i >= len then
      err ~code:"E0103" source start (start + 1) "unterminated string literal"
    else
      match source.[i] with
      | '"' -> Ok (i + 1)
      | '\\' -> (
          match validate_escape source i ~in_char:false with
          | Error _ as error -> error
          | Ok next -> go next)
      | '\n' | '\r' ->
          err ~code:"E0103" source start (start + 1)
            "unterminated string literal"
      | _ -> go (advance_scalar source i)
  in
  go (start + 1)

let scan_raw_string source start =
  let len = String.length source in
  let rec go i =
    if i >= len then
      err ~code:"E0103" source start (start + 2)
        "unterminated raw string literal"
    else
      match source.[i] with
      | '"' -> Ok (i + 1)
      | '\n' | '\r' ->
          err ~code:"E0103" source start (start + 2)
            "unterminated raw string literal"
      | _ -> go (advance_scalar source i)
  in
  go (start + 2)

let scan_fenced_string source start =
  let len = String.length source in
  let after_open = start + 3 in
  let content_start =
    if after_open < len && source.[after_open] = '\n' then after_open + 1
    else if
      after_open + 1 < len
      && source.[after_open] = '\r'
      && source.[after_open + 1] = '\n'
    then after_open + 2
    else after_open
  in
  let rec find i =
    if i + 2 >= len then
      err ~code:"E0103" source start (start + 3)
        "unterminated fenced string literal"
    else if
      source.[i] = '`' && source.[i + 1] = '`' && source.[i + 2] = '`'
    then Ok (i + 3)
    else if source.[i] = '\r' then
      if i + 1 < len && source.[i + 1] = '\n' then find (i + 2)
      else
        err ~code:"E0101" source i (i + 1)
          "carriage return must be followed by line feed"
    else find (advance_scalar source i)
  in
  find content_start

let scan_char source start =
  let len = String.length source in
  if start + 1 >= len then
    err ~code:"E0103" source start (start + 1) "unterminated character literal"
  else
    let after =
      match source.[start + 1] with
      | '\'' ->
          err ~code:"E0106" source start (start + 2) "empty character literal"
      | '\n' | '\r' ->
          err ~code:"E0103" source start (start + 1)
            "unterminated character literal"
      | '\\' -> validate_escape source (start + 1) ~in_char:true
      | _ -> Ok (advance_scalar source (start + 1))
    in
    match after with
    | Error _ as error -> error
    | Ok i ->
        if i >= len then
          err ~code:"E0103" source start (start + 1)
            "unterminated character literal"
        else if source.[i] = '\'' then Ok (i + 1)
        else if source.[i] = '\n' || source.[i] = '\r' then
          err ~code:"E0103" source start (start + 1)
            "unterminated character literal"
        else
          err ~code:"E0106" source start (i + 1)
            "character literal must contain exactly one Unicode scalar value"

let scan_digit_run is_digit source pos =
  let len = String.length source in
  let rec go i last_digit =
    if i >= len then (i, last_digit)
    else
      let c = source.[i] in
      if is_digit c then go (i + 1) true
      else if c = '_' then go (i + 1) false
      else (i, last_digit)
  in
  if pos < len && is_digit source.[pos] then go (pos + 1) true
  else (pos, false)

let scan_required_digits is_digit source lit_start pos missing_msg =
  let len = String.length source in
  if pos >= len || not (is_digit source.[pos]) then
    err ~code:"E0105" source lit_start (min len (pos + 1)) missing_msg
  else
    let next, ok = scan_digit_run is_digit source pos in
    if ok then Ok next
    else
      err ~code:"E0105" source lit_start (min len next)
        "invalid underscore in numeric literal"

let scan_exponent is_digit source lit_start marker =
  let len = String.length source in
  let pos = marker + 1 in
  let pos =
    if
      pos < len && (source.[pos] = '+' || source.[pos] = '-')
    then pos + 1
    else pos
  in
  scan_required_digits is_digit source lit_start pos
    "exponent requires at least one digit"

let check_suffix source lit_start end_off =
  let len = String.length source in
  if end_off < len && (is_ident_start source.[end_off] || is_digit source.[end_off])
  then
    err ~code:"E0105" source lit_start (min len (end_off + 1))
      "invalid suffix on numeric literal"
  else Ok ()

let scan_decimal source start =
  let len = String.length source in
  match
    scan_required_digits is_digit source start start
      "numeric literal requires at least one digit"
  with
  | Error _ as error -> error
  | Ok int_end ->
      let frac =
        if
          int_end + 1 < len
          && source.[int_end] = '.'
          && is_digit source.[int_end + 1]
        then
          match
            scan_required_digits is_digit source start (int_end + 1)
              "expected digit after decimal point"
          with
          | Error _ as error -> error
          | Ok end_off -> Ok (end_off, true)
        else Ok (int_end, false)
      in
      (match frac with
      | Error _ as error -> error
      | Ok (after_frac, is_float) ->
          let exp =
            if
              after_frac < len
              && (source.[after_frac] = 'e' || source.[after_frac] = 'E')
            then
              match scan_exponent is_digit source start after_frac with
              | Error _ as error -> error
              | Ok end_off -> Ok (end_off, true)
            else Ok (after_frac, is_float)
          in
          (match exp with
          | Error _ as error -> error
          | Ok (end_off, is_float) -> (
              match check_suffix source start end_off with
              | Error _ as error -> error
              | Ok () ->
                  Ok
                    ( (if is_float then Token.Float else Token.Int),
                      end_off ))))

let scan_hex source start =
  let len = String.length source in
  match
    scan_required_digits is_hex source start (start + 2)
      "expected at least one hexadecimal digit"
  with
  | Error _ as error -> error
  | Ok mantissa_end ->
      let dot =
        if
          mantissa_end + 1 < len
          && source.[mantissa_end] = '.'
          && is_hex source.[mantissa_end + 1]
        then
          match
            scan_required_digits is_hex source start (mantissa_end + 1)
              "expected hexadecimal digit after decimal point"
          with
          | Error _ as error -> error
          | Ok end_off -> Ok (end_off, true)
        else Ok (mantissa_end, false)
      in
      (match dot with
      | Error _ as error -> error
      | Ok (after_mantissa, has_dot) ->
          let exp =
            if
              after_mantissa < len
              && (source.[after_mantissa] = 'p'
                 || source.[after_mantissa] = 'P')
            then
              match scan_exponent is_digit source start after_mantissa with
              | Error _ as error -> error
              | Ok end_off -> Ok (end_off, true)
            else Ok (after_mantissa, false)
          in
          (match exp with
          | Error _ as error -> error
          | Ok (end_off, has_exp) ->
              if has_dot && not has_exp then
                err ~code:"E0105" source start (end_off + 1)
                  "hexadecimal float requires a p exponent"
              else
                match check_suffix source start end_off with
                | Error _ as error -> error
                | Ok () ->
                    Ok
                      ( (if has_exp then Token.Float else Token.Int),
                        end_off )))

let scan_prefixed source start pred label =
  let len = String.length source in
  let pos = start + 2 in
  if
    pos < len
    && is_digit source.[pos]
    && not (pred source.[pos])
  then
    err ~code:"E0105" source start (min len (pos + 1))
      ("invalid digit in " ^ label ^ " literal")
  else
    match
      scan_required_digits pred source start pos
        ("expected at least one " ^ label ^ " digit")
    with
    | Error _ as error -> error
    | Ok end_off ->
        if end_off < len && is_alnum source.[end_off] then
          err ~code:"E0105" source start (min len (end_off + 1))
            ("invalid digit in " ^ label ^ " literal")
        else Ok (Token.Int, end_off)

let scan_number source start =
  let len = String.length source in
  if start + 1 < len && source.[start] = '0' then
    match source.[start + 1] with
    | 'x' -> scan_hex source start
    | 'o' -> scan_prefixed source start is_octal "octal"
    | 'b' -> scan_prefixed source start is_binary "binary"
    | _ -> scan_decimal source start
  else scan_decimal source start
