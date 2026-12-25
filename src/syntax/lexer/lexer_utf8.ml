open Va_base

let byte source i = Char.code (String.get source i)

let is_cont b = b >= 0x80 && b <= 0xBF

let expected_width b =
  if b < 0x80 then 1
  else if b >= 0xC2 && b <= 0xDF then 2
  else if b >= 0xE0 && b <= 0xEF then 3
  else if b >= 0xF0 && b <= 0xF4 then 4
  else 1

let invalid source start =
  let len = String.length source in
  let end_off = min len (start + expected_width (byte source start)) in
  Error
    (Diagnostic.error ~code:"E0100" ~span:(Span.make start end_off)
       "invalid UTF-8 sequence")

let validate source =
  let len = String.length source in
  if
    len >= 3
    && byte source 0 = 0xEF
    && byte source 1 = 0xBB
    && byte source 2 = 0xBF
  then
    Error
      (Diagnostic.error ~code:"E0101" ~span:(Span.make 0 3)
         "byte-order mark is not allowed")
  else
    let rec go i =
      if i >= len then Ok ()
      else
        let b = byte source i in
        if b < 0x80 then go (i + 1)
        else if b >= 0xC2 && b <= 0xDF then
          if i + 1 < len && is_cont (byte source (i + 1)) then go (i + 2)
          else invalid source i
        else if b >= 0xE0 && b <= 0xEF then
          if i + 2 >= len then invalid source i
          else
            let b1 = byte source (i + 1) and b2 = byte source (i + 2) in
            let b1_ok =
              match b with
              | 0xE0 -> b1 >= 0xA0 && b1 <= 0xBF
              | 0xED -> b1 >= 0x80 && b1 <= 0x9F
              | _ -> is_cont b1
            in
            if b1_ok && is_cont b2 then go (i + 3) else invalid source i
        else if b >= 0xF0 && b <= 0xF4 then
          if i + 3 >= len then invalid source i
          else
            let b1 = byte source (i + 1)
            and b2 = byte source (i + 2)
            and b3 = byte source (i + 3) in
            let b1_ok =
              match b with
              | 0xF0 -> b1 >= 0x90 && b1 <= 0xBF
              | 0xF4 -> b1 >= 0x80 && b1 <= 0x8F
              | _ -> is_cont b1
            in
            if b1_ok && is_cont b2 && is_cont b3 then go (i + 4)
            else invalid source i
        else invalid source i
    in
    go 0

let scalar_at source i =
  let b = byte source i in
  if b < 0x80 then (b, 1)
  else if b < 0xE0 then
    let b1 = byte source (i + 1) in
    (((b land 0x1F) lsl 6) lor (b1 land 0x3F), 2)
  else if b < 0xF0 then
    let b1 = byte source (i + 1) and b2 = byte source (i + 2) in
    ( ((b land 0x0F) lsl 12)
      lor ((b1 land 0x3F) lsl 6)
      lor (b2 land 0x3F),
      3 )
  else
    let b1 = byte source (i + 1)
    and b2 = byte source (i + 2)
    and b3 = byte source (i + 3) in
    ( ((b land 0x07) lsl 18)
      lor ((b1 land 0x3F) lsl 12)
      lor ((b2 land 0x3F) lsl 6)
      lor (b3 land 0x3F),
      4 )
