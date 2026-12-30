(* Ported from tomli's src/tomli/_re.py (MIT License, Copyright
   (c) 2021 Taneli Hukkinen; see THIRD_PARTY_LICENSES.md). The three
   regexes are hand-written matchers with identical prefix-match
   semantics; comments quote the pattern each matcher implements. *)

open Driver_toml_state

let is_digit c = c >= '0' && c <= '9'
let char_at src pos = if pos < String.length src then Some src.[pos] else None

(* Fixed-width digit field as an integer, or [None]. *)
let digits_at src pos count =
  if pos + count > String.length src then None
  else
    let rec go i value =
      if i = count then Some value
      else
        let c = src.[pos + i] in
        if is_digit c then
          go (i + 1) ((value * 10) + Char.code c - Char.code '0')
        else None
    in
    go 0 0

(* [0-9](?:_?[0-9])* and friends: a digit run where single underscores
   may sit between digits. [valid] decides the digit alphabet.
   Returns the end position, or [None] if the first char is invalid. *)
let digit_run src pos valid =
  let len = String.length src in
  if pos < len && valid src.[pos] then
    let rec go pos =
      if pos < len && valid src.[pos] then go (pos + 1)
      else if pos + 1 < len && src.[pos] = '_' && valid src.[pos + 1] then
        go (pos + 2)
      else pos
    in
    Some (go (pos + 1))
  else None

type number_match = { number_end : int; is_float : bool; text : string }

(* RE_NUMBER: a 0x/0b/0o integer, or a signed decimal integer with an
   optional floatpart group (fraction and/or exponent). *)
let match_number src pos =
  let make number_end is_float =
    Some { number_end; is_float; text = String.sub src pos (number_end - pos) }
  in
  let prefixed =
    if char_at src pos = Some '0' then
      match char_at src (pos + 1) with
      | Some 'x' ->
          digit_run src (pos + 2) (fun c ->
              is_digit c || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))
      | Some 'b' -> digit_run src (pos + 2) (fun c -> c = '0' || c = '1')
      | Some 'o' -> digit_run src (pos + 2) (fun c -> c >= '0' && c <= '7')
      | _ -> None
    else None
  in
  match prefixed with
  | Some number_end -> make number_end false
  | None -> (
      let start =
        match char_at src pos with Some ('+' | '-') -> pos + 1 | _ -> pos
      in
      let int_end =
        match char_at src start with
        | Some '0' -> Some (start + 1)
        | Some c when c >= '1' && c <= '9' -> digit_run src start is_digit
        | _ -> None
      in
      match int_end with
      | None -> None
      | Some int_end ->
          (* floatpart: fractional part, then exponent part, each
             optional; the group matches (possibly empty) always, and
             tomli treats a non-empty group as a float. *)
          let frac_end =
            if char_at src int_end = Some '.' then
              match digit_run src (int_end + 1) is_digit with
              | Some number_end -> number_end
              | None -> int_end
            else int_end
          in
          let exp_end =
            match char_at src frac_end with
            | Some ('e' | 'E') -> (
                let digits_start =
                  match char_at src (frac_end + 1) with
                  | Some ('+' | '-') -> frac_end + 2
                  | _ -> frac_end + 1
                in
                match digit_run src digits_start is_digit with
                | Some number_end -> number_end
                | None -> frac_end)
            | _ -> frac_end
          in
          make exp_end (exp_end > int_end))

type time_match = {
  time_end : int;
  hour : int;
  minute : int;
  second : int option;
  micros : int option;
}

(* _TIME_RE_STR: HH:MM with optional :SS and fractional seconds. *)
let match_time_at src pos =
  let two_digits_in pos lo hi =
    match digits_at src pos 2 with
    | Some value -> if value >= lo && value <= hi then Some value else None
    | None -> None
  in
  match (two_digits_in pos 0 23, char_at src (pos + 2)) with
  | Some hour, Some ':' -> (
      match two_digits_in (pos + 3) 0 59 with
      | None -> None
      | Some minute -> (
          let base =
            { time_end = pos + 5; hour; minute; second = None; micros = None }
          in
          if char_at src (pos + 5) <> Some ':' then Some base
          else
            match two_digits_in (pos + 6) 0 59 with
            | None -> Some base
            | Some second ->
                let with_second =
                  { base with time_end = pos + 8; second = Some second }
                in
                if char_at src (pos + 8) <> Some '.' then Some with_second
                else
                  let rec count_digits i =
                    match char_at src i with
                    | Some c when is_digit c -> count_digits (i + 1)
                    | _ -> i
                  in
                  let digits_end = count_digits (pos + 9) in
                  if digits_end = pos + 9 then Some with_second
                  else
                    let kept = min 6 (digits_end - (pos + 9)) in
                    let micros =
                      match digits_at src (pos + 9) kept with
                      | Some value ->
                          let rec scale v n =
                            if n = 6 then v else scale (v * 10) (n + 1)
                          in
                          scale value kept
                      | None -> 0
                    in
                    Some
                      {
                        with_second with
                        time_end = digits_end;
                        micros = Some micros;
                      }))
  | _ -> None

let match_localtime src pos = match_time_at src pos

type datetime_match = {
  datetime_end : int;
  year : int;
  month : int;
  day : int;
  time : time_match option;
  zulu : bool;
  offset_sign : int option;
  offset_hour : int option;
  offset_minute : int option;
}

(* RE_DATETIME: a date, optionally followed by a time and an offset. *)
let match_datetime src pos =
  let in_range pos count lo hi =
    match digits_at src pos count with
    | Some value -> if value >= lo && value <= hi then Some value else None
    | None -> None
  in
  match
    ( digits_at src pos 4,
      char_at src (pos + 4),
      in_range (pos + 5) 2 1 12,
      char_at src (pos + 7),
      in_range (pos + 8) 2 1 31 )
  with
  | Some year, Some '-', Some month, Some '-', Some day -> (
      let base =
        {
          datetime_end = pos + 10;
          year;
          month;
          day;
          time = None;
          zulu = false;
          offset_sign = None;
          offset_hour = None;
          offset_minute = None;
        }
      in
      match char_at src (pos + 10) with
      | Some ('T' | 't' | ' ') -> (
          match match_time_at src (pos + 11) with
          | None -> Some base
          | Some time -> (
              let with_time =
                { base with datetime_end = time.time_end; time = Some time }
              in
              match char_at src time.time_end with
              | Some ('Z' | 'z') ->
                  Some
                    {
                      with_time with
                      datetime_end = time.time_end + 1;
                      zulu = true;
                    }
              | Some (('+' | '-') as sign) -> (
                  match
                    ( in_range (time.time_end + 1) 2 0 23,
                      char_at src (time.time_end + 3),
                      in_range (time.time_end + 4) 2 0 59 )
                  with
                  | Some offset_hour, Some ':', Some offset_minute ->
                      Some
                        {
                          with_time with
                          datetime_end = time.time_end + 6;
                          offset_sign = Some (if sign = '+' then 1 else -1);
                          offset_hour = Some offset_hour;
                          offset_minute = Some offset_minute;
                        }
                  | _ -> Some with_time)
              | _ -> Some with_time))
      | _ -> Some base)
  | _ -> None

let time_of_match (m : time_match) : time =
  {
    hour = m.hour;
    minute = m.minute;
    second = (match m.second with Some s -> s | None -> 0);
    microsecond = (match m.micros with Some us -> us | None -> 0);
  }

let valid_date year month day =
  if year < 1 || year > 9999 then false
  else
    let leap = year mod 4 = 0 && (year mod 100 <> 0 || year mod 400 = 0) in
    let days =
      [|
        31; (if leap then 29 else 28); 31; 30; 31; 30; 31; 31; 30; 31; 30; 31;
      |]
    in
    month >= 1 && month <= 12 && day >= 1 && day <= days.(month - 1)

let match_to_datetime m =
  let year = m.year and month = m.month and day = m.day in
  if not (valid_date year month day) then Error "Invalid date or datetime"
  else
    let date = { year; month; day } in
    match m.time with
    | None -> Ok (Local_date date)
    | Some time_match -> (
        let time = time_of_match time_match in
        match (m.offset_sign, m.offset_hour, m.offset_minute) with
        | Some sign, Some hour, Some minute ->
            Ok (Offset_datetime (date, time, sign * ((hour * 60) + minute)))
        | _ when m.zulu -> Ok (Offset_datetime (date, time, 0))
        | _ -> Ok (Local_datetime (date, time)))

let match_to_localtime m = Local_time (time_of_match m)

let match_to_number src pos m =
  if m.is_float then
    (* Python float() and OCaml float_of_string both accept the
       underscores TOML allows between digits. *)
    try Ok (Float (float_of_string m.text))
    with Failure _ -> Error "Invalid value"
  else
    (* Direct integer decode, preserving [Int64.of_string] results:
       decimal overflow is an error, prefixed forms wrap modulo
       2^64 exactly as [Int64.of_string] does for in-range widths;
       absurd widths fall back to [Int64.of_string]. *)
    let stop = m.number_end in
    if
      pos + 2 < stop
      && src.[pos] = '0'
      && (src.[pos + 1] = 'x' || src.[pos + 1] = 'b' || src.[pos + 1] = 'o')
    then
      let base = match src.[pos + 1] with 'x' -> 16L | 'b' -> 2L | _ -> 8L in
      let digit c =
        if c >= '0' && c <= '9' then Char.code c - Char.code '0'
        else if c >= 'a' && c <= 'f' then Char.code c - Char.code 'a' + 10
        else Char.code c - Char.code 'A' + 10
      in
      let rec go i value =
        if i = stop then Ok (Integer value)
        else if src.[i] = '_' then go (i + 1) value
        else
          go (i + 1)
            (Int64.add (Int64.mul value base) (Int64.of_int (digit src.[i])))
      in
      if stop - pos > 34 then
        try Ok (Integer (Int64.of_string m.text))
        with Failure _ -> Error "Invalid value"
      else go (pos + 2) 0L
    else
      let negative, start =
        match src.[pos] with
        | '-' -> (true, pos + 1)
        | '+' -> (false, pos + 1)
        | _ -> (false, pos)
      in
      (* Accumulate as unsigned magnitude in int64 bits; limit is
         2^63 for negatives, 2^63 - 1 otherwise. *)
      let rec go i value =
        if i = stop then
          Ok (Integer (if negative then Int64.neg value else value))
        else if src.[i] = '_' then go (i + 1) value
        else
          let digit = Char.code src.[i] - Char.code '0' in
          (* value * 10 + digit <= limit, checked without overflow:
             for the negative limit, [limit] is min_int whose unsigned
             magnitude is 2^63; compare in unsigned space. *)
          let unsigned_limit =
            if negative then Int64.min_int else Int64.max_int
          in
          if
            Int64.unsigned_compare value
              (Int64.unsigned_div
                 (Int64.sub unsigned_limit (Int64.of_int digit))
                 10L)
            > 0
          then Error "Invalid value"
          else go (i + 1) (Int64.add (Int64.mul value 10L) (Int64.of_int digit))
      in
      go start 0L
