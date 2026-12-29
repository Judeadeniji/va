open Driver_lsp_json

(* Decode one UTF-8 code point at byte [i]. Returns (code point, byte
   length). Invalid bytes decode as a single replacement unit so a
   malformed buffer cannot wedge position conversion. *)
let decode text i =
  let n = String.length text in
  if i >= n then (0, 0)
  else
    let b0 = Char.code text.[i] in
    let cont j =
      if i + j < n then
        let b = Char.code text.[i + j] in
        if b >= 0x80 && b < 0xC0 then Some (b land 0x3F) else None
      else None
    in
    if b0 < 0x80 then (b0, 1)
    else if b0 >= 0xC2 && b0 < 0xE0 then
      match cont 1 with
      | Some c1 -> (((b0 land 0x1F) lsl 6) lor c1, 2)
      | None -> (0xFFFD, 1)
    else if b0 >= 0xE0 && b0 < 0xF0 then
      match (cont 1, cont 2) with
      | Some c1, Some c2 -> (((b0 land 0x0F) lsl 12) lor (c1 lsl 6) lor c2, 3)
      | _ -> (0xFFFD, 1)
    else if b0 >= 0xF0 && b0 < 0xF5 then
      match (cont 1, cont 2, cont 3) with
      | Some c1, Some c2, Some c3 ->
          (((b0 land 0x07) lsl 18) lor (c1 lsl 12) lor (c2 lsl 6) lor c3, 4)
      | _ -> (0xFFFD, 1)
    else (0xFFFD, 1)

let utf16_units cp = if cp > 0xFFFF then 2 else 1

let line_start_of text line =
  let n = String.length text in
  let rec go i l =
    if l >= line then i
    else if i >= n then n
    else if text.[i] = '\n' then go (i + 1) (l + 1)
    else go (i + 1) l
  in
  go 0 0

let offset_of_position text line character =
  let n = String.length text in
  let start = line_start_of text (max 0 line) in
  let rec go i units =
    if units >= character || i >= n || text.[i] = '\n' then i
    else
      let cp, len = decode text i in
      let width = utf16_units cp in
      (* A position inside a surrogate pair snaps to the code point. *)
      if units + width > character then i else go (i + len) (units + width)
  in
  go start 0

let position_of_offset text offset =
  let offset = max 0 (min offset (String.length text)) in
  let line = ref 0 in
  let line_start = ref 0 in
  for i = 0 to offset - 1 do
    if text.[i] = '\n' then (
      incr line;
      line_start := i + 1)
  done;
  let rec units i acc =
    if i >= offset then acc
    else
      let cp, len = decode text i in
      if i + len > offset then acc else units (i + len) (acc + utf16_units cp)
  in
  (!line, units !line_start 0)

let utf16_length text start stop =
  let stop = min stop (String.length text) in
  let rec go i acc =
    if i >= stop then acc
    else
      let cp, len = decode text i in
      if i + len > stop then acc + 1 else go (i + len) (acc + utf16_units cp)
  in
  go (max 0 start) 0

let position_json text offset =
  let line, character = position_of_offset text offset in
  JObj
    [
      ("line", JNum (float_of_int line));
      ("character", JNum (float_of_int character));
    ]

let range_json text start_off end_off =
  JObj
    [
      ("start", position_json text start_off);
      ("end", position_json text (max start_off end_off));
    ]

let is_word_char c =
  (c >= 'a' && c <= 'z')
  || (c >= 'A' && c <= 'Z')
  || (c >= '0' && c <= '9')
  || c = '_'

let word_at text offset =
  let n = String.length text in
  if n = 0 then None
  else
    let offset = max 0 (min offset n) in
    (* A cursor just past the last character of a word still counts. *)
    let probe =
      if offset < n && is_word_char text.[offset] then offset
      else if offset > 0 && is_word_char text.[offset - 1] then offset - 1
      else -1
    in
    if probe < 0 then None
    else
      let start = ref probe in
      while !start > 0 && is_word_char text.[!start - 1] do
        decr start
      done;
      let stop = ref probe in
      while !stop < n && is_word_char text.[!stop] do
        incr stop
      done;
      Some (String.sub text !start (!stop - !start), !start, !stop)

let chain_before text offset =
  match word_at text offset with
  | Some (word, start, _) ->
      let rec extend acc start =
        if start >= 2 && text.[start - 1] = '.' && is_word_char text.[start - 2]
        then
          match word_at text (start - 2) with
          | Some (prev, prev_start, prev_stop) when prev_stop = start - 1 ->
              extend (prev :: acc) prev_start
          | _ -> (acc, start)
        else (acc, start)
      in
      extend [ word ] start
  | None ->
      (* Cursor right after a dot: the receiver chain ends at the dot. *)
      let offset = max 0 (min offset (String.length text)) in
      if offset > 0 && text.[offset - 1] = '.' then
        match word_at text (offset - 1) with
        | Some (word, start, stop) when stop = offset - 1 ->
            let rec extend acc start =
              if
                start >= 2
                && text.[start - 1] = '.'
                && is_word_char text.[start - 2]
              then
                match word_at text (start - 2) with
                | Some (prev, prev_start, prev_stop) when prev_stop = start - 1
                  ->
                    extend (prev :: acc) prev_start
                | _ -> (acc, start)
              else (acc, start)
            in
            extend [ word ] start
        | _ -> ([], offset)
      else ([], offset)

let line_bounds text offset =
  let n = String.length text in
  let offset = max 0 (min offset n) in
  let start = ref offset in
  while !start > 0 && text.[!start - 1] <> '\n' do
    decr start
  done;
  let stop = ref offset in
  while !stop < n && text.[!stop] <> '\n' do
    incr stop
  done;
  (!start, !stop)
