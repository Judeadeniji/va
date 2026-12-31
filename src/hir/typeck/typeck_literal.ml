(* Integer literal value/magnitude/fit checks. *)

let int_literal_value text =
  let clean = String.concat "" (String.split_on_char '_' text) in
  let neg, body =
    if String.length clean > 0 && clean.[0] = '-' then
      (true, String.sub clean 1 (String.length clean - 1))
    else (false, clean)
  in
  let parsed =
    try
      if
        String.length body > 2
        && body.[0] = '0'
        && (body.[1] = 'x' || body.[1] = 'X')
      then
        Some
          (Int64.of_string ("0x" ^ String.sub body 2 (String.length body - 2)))
      else if String.length body > 2 && body.[0] = '0' && body.[1] = 'o' then
        Some
          (Int64.of_string ("0o" ^ String.sub body 2 (String.length body - 2)))
      else if String.length body > 2 && body.[0] = '0' && body.[1] = 'b' then
        Some
          (Int64.of_string ("0b" ^ String.sub body 2 (String.length body - 2)))
      else Some (Int64.of_string body)
    with Failure _ -> None
  in
  Option.map (fun v -> if neg then Int64.neg v else v) parsed

(* Decimal magnitude of an integer literal as a digit string, so u64/usize
   literals above Int64.max_int and the i64 minimum magnitude check
   correctly (D-TYP-1). Returns (negative, magnitude) with no leading
   zeroes, or None for non-integer text. *)
let int_literal_magnitude text =
  let clean = String.concat "" (String.split_on_char '_' text) in
  let neg, body =
    if String.length clean > 0 && clean.[0] = '-' then
      (true, String.sub clean 1 (String.length clean - 1))
    else (false, clean)
  in
  let radix, digits =
    if
      String.length body > 2
      && body.[0] = '0'
      && (body.[1] = 'x' || body.[1] = 'X')
    then (16, String.sub body 2 (String.length body - 2))
    else if String.length body > 2 && body.[0] = '0' && body.[1] = 'o' then
      (8, String.sub body 2 (String.length body - 2))
    else if String.length body > 2 && body.[0] = '0' && body.[1] = 'b' then
      (2, String.sub body 2 (String.length body - 2))
    else (10, body)
  in
  let digit_value c =
    match c with
    | '0' .. '9' -> Some (Char.code c - Char.code '0')
    | 'a' .. 'f' -> Some (Char.code c - Char.code 'a' + 10)
    | 'A' .. 'F' -> Some (Char.code c - Char.code 'A' + 10)
    | _ -> None
  in
  if digits = "" then None
  else
    (* Little-endian decimal digits, multiply-add per input digit. *)
    let acc = ref [ 0 ] in
    let ok = ref true in
    String.iter
      (fun c ->
        match digit_value c with
        | Some d when d < radix ->
            let carry = ref d in
            acc :=
              List.map
                (fun digit ->
                  let v = (digit * radix) + !carry in
                  carry := v / 10;
                  v mod 10)
                !acc;
            while !carry > 0 do
              acc := !acc @ [ !carry mod 10 ];
              carry := !carry / 10
            done
        | _ -> ok := false)
      digits;
    if not !ok then None
    else
      let magnitude =
        List.rev !acc
        |> List.map (fun d -> String.make 1 (Char.chr (Char.code '0' + d)))
        |> String.concat ""
      in
      let rec strip s =
        if String.length s > 1 && s.[0] = '0' then
          strip (String.sub s 1 (String.length s - 1))
        else s
      in
      Some (neg, strip magnitude)

let int_literal_fits text width =
  match int_literal_magnitude text with
  | None -> false
  | Some (neg, magnitude) ->
      let limit =
        match (width, neg) with
        | Hir.I8, true -> "128"
        | Hir.I8, false -> "127"
        | Hir.I16, true -> "32768"
        | Hir.I16, false -> "32767"
        | Hir.I32, true -> "2147483648"
        | Hir.I32, false -> "2147483647"
        | (Hir.I64 | Hir.Isize), true -> "9223372036854775808"
        | (Hir.I64 | Hir.Isize), false -> "9223372036854775807"
        | Hir.U8, _ -> "255"
        | Hir.U16, _ -> "65535"
        | Hir.U32, _ -> "4294967295"
        | (Hir.U64 | Hir.Usize), _ -> "18446744073709551615"
      in
      let unsigned_width =
        match width with
        | Hir.U8 | Hir.U16 | Hir.U32 | Hir.U64 | Hir.Usize -> true
        | Hir.I8 | Hir.I16 | Hir.I32 | Hir.I64 | Hir.Isize -> false
      in
      if neg && unsigned_width && magnitude <> "0" then false
      else
        String.length magnitude < String.length limit
        || (String.length magnitude = String.length limit && magnitude <= limit)

let literal_base_ty text =
  if text = "true" || text = "false" then Some Hir.Ty_bool
  else if String.length text > 0 && text.[0] = '"' then Some Hir.Ty_str
  else if String.length text > 0 && text.[0] = '\'' then Some Hir.Ty_char
  else if int_literal_magnitude text <> None then Some (Hir.Ty_int Hir.I32)
  else None

(* Width a literal takes with no expected integer type: i32 by default
   (D-TYP-1), widening to i64 then u64 when the value does not fit, so
   a large literal is never silently truncated. None when it fits no
   integer type. *)
let int_literal_default_width text =
  if int_literal_fits text Hir.I32 then Some Hir.I32
  else if int_literal_fits text Hir.I64 then Some Hir.I64
  else if int_literal_fits text Hir.U64 then Some Hir.U64
  else None
