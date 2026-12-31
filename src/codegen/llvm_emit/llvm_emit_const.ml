open Va_hir
open Va_mir
module T = Llvm_emit_type
module S = Llvm_emit_state

let unescape_string kind text =
  let strip_prefix p s =
    if
      String.length s >= String.length p && String.sub s 0 (String.length p) = p
    then String.sub s (String.length p) (String.length s - String.length p)
    else s
  in
  match kind with
  | Hir.Lit_raw_string ->
      let s = strip_prefix "r\"" text in
      if String.length s > 0 && s.[String.length s - 1] = '"' then
        String.sub s 0 (String.length s - 1)
      else s
  | Hir.Lit_fenced_string ->
      let s = strip_prefix "```" text in
      let s =
        if String.length s >= 3 && String.sub s (String.length s - 3) 3 = "```"
        then String.sub s 0 (String.length s - 3)
        else s
      in
      if String.length s > 0 && s.[0] = '\n' then
        String.sub s 1 (String.length s - 1)
      else s
  | Hir.Lit_string | Hir.Lit_int | Hir.Lit_float | Hir.Lit_char | Hir.Lit_bool
    ->
      let s =
        if
          String.length text >= 2
          && text.[0] = '"'
          && text.[String.length text - 1] = '"'
        then String.sub text 1 (String.length text - 2)
        else text
      in
      let buf = Buffer.create (String.length s) in
      let i = ref 0 in
      while !i < String.length s do
        if s.[!i] = '\\' && !i + 1 < String.length s then (
          (match s.[!i + 1] with
          | 'n' -> Buffer.add_char buf '\n'
          | 't' -> Buffer.add_char buf '\t'
          | 'r' -> Buffer.add_char buf '\r'
          | '0' -> Buffer.add_char buf '\000'
          | '\\' -> Buffer.add_char buf '\\'
          | '"' -> Buffer.add_char buf '"'
          | '\'' -> Buffer.add_char buf '\''
          | 'x' when !i + 3 < String.length s ->
              let hex = String.sub s (!i + 2) 2 in
              (match int_of_string_opt ("0x" ^ hex) with
              | Some n -> Buffer.add_char buf (Char.chr (n land 0xff))
              | None -> Buffer.add_string buf "\\x");
              i := !i + 2
          | 'u' when !i + 2 < String.length s && s.[!i + 2] = '{' -> (
              match String.index_from_opt s (!i + 3) '}' with
              | Some close ->
                  let hex = String.sub s (!i + 3) (close - !i - 3) in
                  (match int_of_string_opt ("0x" ^ hex) with
                  | Some n -> Buffer.add_utf_8_uchar buf (Uchar.of_int n)
                  | None -> ());
                  i := close - !i - 1
              | None -> Buffer.add_char buf 'u')
          | c -> Buffer.add_char buf c);
          i := !i + 2)
        else (
          Buffer.add_char buf s.[!i];
          incr i)
      done;
      Buffer.contents buf

let parse_int_text text =
  let s = String.concat "" (String.split_on_char '_' text) in
  match Int64.of_string_opt s with
  | Some n -> Int64.to_string n
  | None -> (
      (* Hex/octal/binary beyond i64, or float-shaped: pass through
         normalised prefixes LLVM accepts (0x..). *)
      match String.length s with
      | n when n > 2 && s.[0] = '0' && (s.[1] = 'o' || s.[1] = 'b') ->
          let radix = if s.[1] = 'o' then 8 else 2 in
          let digits = String.sub s 2 (n - 2) in
          let acc = ref 0L in
          String.iter
            (fun c ->
              let d =
                match c with
                | '0' .. '9' -> Char.code c - Char.code '0'
                | _ -> 0
              in
              acc :=
                Int64.add (Int64.mul !acc (Int64.of_int radix)) (Int64.of_int d))
            digits;
          Int64.to_string !acc
      | _ -> s)

let char_code text =
  let inner =
    if String.length text >= 2 && text.[0] = '\'' then
      String.sub text 1 (String.length text - 2)
    else text
  in
  let s = unescape_string Hir.Lit_string inner in
  if String.length s = 0 then "0"
  else
    let d = String.get_utf_8_uchar s 0 in
    string_of_int (Uchar.to_int (Uchar.utf_decode_uchar d))

let const_operand st (v : Mir.value) kind text =
  let bits = T.ptr_bits st.S.env.ctx in
  match kind with
  | Hir.Lit_int -> parse_int_text text
  | Hir.Lit_bool -> if text = "true" then "true" else "false"
  | Hir.Lit_char -> char_code text
  | Hir.Lit_float -> (
      let s = String.concat "" (String.split_on_char '_' text) in
      match float_of_string_opt s with
      | Some f ->
          (* Exact LLVM hex float; decimal printing loses precision
             and exponent form without a dot is invalid LLVM. An f32
             literal must first round to binary32: LLVM spells a
             float constant as the 16-hex-digit pattern of that f32
             value widened exactly to f64, and rejects the raw f64
             pattern of the parsed decimal in a float slot. *)
          let f =
            if v.Mir.vty = Hir.Ty_float 32 then
              Int32.float_of_bits (Int32.bits_of_float f)
            else f
          in
          Printf.sprintf "0x%016LX" (Int64.bits_of_float f)
      | None -> s)
  | Hir.Lit_string | Hir.Lit_raw_string | Hir.Lit_fenced_string -> (
      let content = unescape_string kind text in
      let name, len = S.string_global st content in
      match v.Mir.vty with
      | Hir.Ty_sentinel_pointer _ | Hir.Ty_many_pointer _ ->
          (* C string literal: pointer to the static bytes; the global
             is emitted NUL-terminated (see collect_strings). *)
          name
      | _ ->
          let agg = S.fresh st in
          S.line st
            (Printf.sprintf
               "  %s = insertvalue { ptr, i%d } zeroinitializer, ptr %s, 0" agg
               bits name);
          let agg2 = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = insertvalue { ptr, i%d } %s, i%d %d, 1" agg2
               bits agg bits len);
          agg2)
