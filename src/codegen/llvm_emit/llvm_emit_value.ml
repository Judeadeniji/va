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
             and exponent form without a dot is invalid LLVM. *)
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

let insert st ty agg elem_ty elem idx =
  let r = S.fresh st in
  S.line st
    (Printf.sprintf "  %s = insertvalue %s %s, %s %s, %d" r ty agg elem_ty elem
       idx);
  r

let extract_idx st ty agg idx =
  let r = S.fresh st in
  S.line st (Printf.sprintf "  %s = extractvalue %s %s, %d" r ty agg idx);
  r

let store_load st src_ty operand dst_ty =
  let slot = S.fresh st in
  S.line st (Printf.sprintf "  %s = alloca %s" slot src_ty);
  S.line st (Printf.sprintf "  store %s %s, ptr %s" src_ty operand slot);
  let r = S.fresh st in
  S.line st (Printf.sprintf "  %s = load %s, ptr %s" r dst_ty slot);
  r

let rec convert st (v : Mir.value) operand target =
  let ctx = st.S.env.ctx in
  let src = v.Mir.vty in
  let src_ll = T.llvm_ty ctx src in
  let dst_ll = T.llvm_ty ctx target in
  if src_ll = dst_ll then operand
  else
    match (src, target) with
    | _, Hir.Ty_void | _, Hir.Ty_never -> operand
    | Hir.Ty_void, _ | Hir.Ty_never, _ -> T.zero ctx target
    | Hir.Ty_null, Hir.Ty_optional _ -> "zeroinitializer"
    | Hir.Ty_array (Some n, _), Hir.Ty_slice _ ->
        let slot = S.fresh st in
        S.line st (Printf.sprintf "  %s = alloca %s" slot src_ll);
        S.line st (Printf.sprintf "  store %s %s, ptr %s" src_ll operand slot);
        let base = S.fresh st in
        S.line st
          (Printf.sprintf "  %s = getelementptr %s, ptr %s, i64 0, i64 0" base
             src_ll slot);
        let agg = insert st dst_ll "zeroinitializer" "ptr" base 0 in
        insert st dst_ll agg
          (Printf.sprintf "i%d" (T.ptr_bits ctx))
          (string_of_int n) 1
    | Hir.Ty_optional inner, _ when inner = target ->
        extract_idx st src_ll operand 1
    | _, Hir.Ty_optional inner -> (
        let agg = insert st dst_ll "zeroinitializer" "i1" "true" 0 in
        let inner_op =
          if src = inner then operand else convert st v operand inner
        in
        match inner with
        | Hir.Ty_void | Hir.Ty_never -> insert st dst_ll agg "i8" "0" 1
        | _ -> insert st dst_ll agg (T.llvm_ty ctx inner) inner_op 1)
    | Hir.Ty_error_union (payload, _), _ when payload = target ->
        extract_idx st src_ll operand 1
    | _, Hir.Ty_error_union (payload, _) ->
        if src = payload then
          match payload with
          | Hir.Ty_void | Hir.Ty_never ->
              insert st dst_ll "zeroinitializer" "i8" "0" 1
          | _ ->
              insert st dst_ll "zeroinitializer" (T.llvm_ty ctx payload) operand
                1
        else
          (* Error value into union: tag = discriminant + 1. *)
          let tag = error_tag_of st v operand in
          let tag1 = S.fresh st in
          S.line st (Printf.sprintf "  %s = add i32 %s, 1" tag1 tag);
          insert st dst_ll "zeroinitializer" "i32" tag1 0
    | Hir.Ty_error_union _, Hir.Ty_named _ ->
        (* Narrowed error value: tag-1 is the variant discriminant. *)
        let tag = extract_idx st src_ll operand 0 in
        let disc = S.fresh st in
        S.line st (Printf.sprintf "  %s = sub i32 %s, 1" disc tag);
        insert st dst_ll "zeroinitializer" "i32" disc 0
    | Hir.Ty_error_union _, Hir.Ty_error -> extract_idx st src_ll operand 0
    | Hir.Ty_named _, Hir.Ty_error ->
        let tag = error_tag_of st v operand in
        let base =
          match src with
          | Hir.Ty_named path ->
              T.error_tag_base ctx
                (match List.rev path with n :: _ -> n | [] -> "")
          | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _
          | Hir.Ty_float _ | Hir.Ty_char | Hir.Ty_str | Hir.Ty_optional _
          | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
          | Hir.Ty_slice _ | Hir.Ty_array _ | Hir.Ty_tuple _ | Hir.Ty_range _
          | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _
          | Hir.Ty_error_union _ | Hir.Ty_error | Hir.Ty_join_handle _
          | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
          | Hir.Ty_invalid ->
              0
        in
        let r = S.fresh st in
        S.line st (Printf.sprintf "  %s = add i32 %s, %d" r tag (base + 1));
        r
    | _, Hir.Ty_union members
      when List.for_all
             (function Hir.Ty_literal _ -> true | _ -> false)
             members ->
        operand
    | Hir.Ty_union members, _
      when List.for_all
             (function Hir.Ty_literal _ -> true | _ -> false)
             members ->
        operand
    | _, Hir.Ty_union members ->
        let idx =
          let rec go i = function
            | [] -> 0
            | m :: rest -> if m = src then i else go (i + 1) rest
          in
          go 0 members
        in
        let agg =
          insert st dst_ll "zeroinitializer" "i32" (string_of_int idx) 0
        in
        let slot = S.fresh st in
        S.line st (Printf.sprintf "  %s = alloca %s" slot dst_ll);
        S.line st (Printf.sprintf "  store %s %s, ptr %s" dst_ll agg slot);
        let payload = S.fresh st in
        S.line st
          (Printf.sprintf "  %s = getelementptr %s, ptr %s, i64 0, i32 1"
             payload dst_ll slot);
        S.line st
          (Printf.sprintf "  store %s %s, ptr %s" src_ll operand payload);
        let r = S.fresh st in
        S.line st (Printf.sprintf "  %s = load %s, ptr %s" r dst_ll slot);
        r
    | Hir.Ty_union members, _ ->
        let slot = S.fresh st in
        S.line st (Printf.sprintf "  %s = alloca %s" slot src_ll);
        S.line st (Printf.sprintf "  store %s %s, ptr %s" src_ll operand slot);
        let payload = S.fresh st in
        S.line st
          (Printf.sprintf "  %s = getelementptr %s, ptr %s, i64 0, i32 1"
             payload src_ll slot);
        ignore members;
        let r = S.fresh st in
        S.line st (Printf.sprintf "  %s = load %s, ptr %s" r dst_ll payload);
        r
    | Hir.Ty_slice _, Hir.Ty_pointer _
    | Hir.Ty_str, Hir.Ty_pointer _
    | Hir.Ty_slice _, Hir.Ty_many_pointer _
    | Hir.Ty_str, Hir.Ty_many_pointer _
    | Hir.Ty_slice _, Hir.Ty_sentinel_pointer _
    | Hir.Ty_str, Hir.Ty_sentinel_pointer _ ->
        extract_idx st src_ll operand 0
    | _ -> scalar_convert st v operand target src_ll dst_ll

and error_tag_of st (v : Mir.value) operand =
  match v.Mir.vty with
  | Hir.Ty_error -> operand
  | Hir.Ty_named _ ->
      extract_idx st (T.llvm_ty st.S.env.ctx v.Mir.vty) operand 0
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_tuple _ | Hir.Ty_range _ | Hir.Ty_record _
  | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_join_handle _
  | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
  | Hir.Ty_invalid ->
      "0"

and scalar_convert st (v : Mir.value) operand target src_ll dst_ll =
  let ctx = st.S.env.ctx in
  let src = v.Mir.vty in
  let emit op =
    let r = S.fresh st in
    S.line st
      (Printf.sprintf "  %s = %s %s %s to %s" r op src_ll operand dst_ll);
    r
  in
  match (T.int_bits ctx src, T.int_bits ctx target) with
  | Some sb, Some db ->
      if sb = db then operand
      else if db < sb then emit "trunc"
      else if T.is_signed_int src then emit "sext"
      else emit "zext"
  | Some _, None when T.is_float target ->
      if T.is_signed_int src then emit "sitofp" else emit "uitofp"
  | None, Some _ when T.is_float src ->
      if T.is_signed_int target then emit "fptosi" else emit "fptoui"
  | None, None when T.is_float src && T.is_float target ->
      let sb = match src with Hir.Ty_float b -> b | _ -> 64 in
      let db = match target with Hir.Ty_float b -> b | _ -> 64 in
      if sb = db then operand
      else if db < sb then emit "fptrunc"
      else emit "fpext"
  | Some _, None when dst_ll = "ptr" -> emit "inttoptr"
  | None, Some _ when src_ll = "ptr" -> emit "ptrtoint"
  | _ ->
      if src_ll = "ptr" || dst_ll = "ptr" then operand
      else store_load st src_ll operand dst_ll

let convert_checked_int st (v : Mir.value) operand target unwind =
  let ctx = st.S.env.ctx in
  match (T.int_bits ctx v.Mir.vty, T.int_bits ctx target) with
  | None, Some db when T.is_float v.Mir.vty ->
      (* D-SAF/D-CMP-3: float-to-int cast traps on NaN/inf/out of range
         instead of emitting poison-producing bare fptosi/fptoui. *)
      let src_ll = T.llvm_ty ctx v.Mir.vty in
      let signed_dst = T.is_signed_int target in
      let lo, hi =
        if signed_dst then
          ( Printf.sprintf "%.1f" (-.(2. ** float_of_int (db - 1))),
            Printf.sprintf "%.1f" (2. ** float_of_int (db - 1)) )
        else ("0.0", Printf.sprintf "%.1f" (2. ** float_of_int db))
      in
      let check op bound =
        let bad = S.fresh st in
        S.line st
          (Printf.sprintf "  %s = fcmp %s %s %s, %s" bad op src_ll operand bound);
        S.branch_on st bad unwind "float cast out of range"
      in
      check "uno" "0.0";
      check "olt" lo;
      check "oge" hi;
      convert st v operand target
  | Some sb, Some db
    when sb > db
         || (sb = db && T.is_signed_int v.Mir.vty <> T.is_signed_int target) ->
      let src_ll = T.llvm_ty ctx v.Mir.vty in
      let signed_src = T.is_signed_int v.Mir.vty in
      let signed_dst = T.is_signed_int target in
      (* Bounds expressed in the source type. When the source is unsigned
         and the destination signed, only the upper bound can fail; when
         the source is signed and destination unsigned, negatives fail
         plus the upper bound when narrowing. *)
      let checks = ref [] in
      if signed_src && not signed_dst then
        checks := ("icmp slt", "0") :: !checks;
      if signed_dst && signed_src then
        checks :=
          ( "icmp slt",
            Int64.to_string (Int64.neg (Int64.shift_left 1L (db - 1))) )
          :: !checks;
      let hi =
        if signed_dst then
          Int64.to_string (Int64.sub (Int64.shift_left 1L (db - 1)) 1L)
        else if db >= 64 then "-1"
        else Int64.to_string (Int64.sub (Int64.shift_left 1L db) 1L)
      in
      if not (db >= 64 && not signed_dst) then
        checks :=
          ((if signed_src then "icmp sgt" else "icmp ugt"), hi) :: !checks;
      List.iter
        (fun (op, bound) ->
          let bad = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = %s %s %s, %s" bad op src_ll operand bound);
          S.branch_on st bad unwind "integer cast out of range")
        !checks;
      convert st v operand target
  | _ -> convert st v operand target

let build_aggregate st ty kind values operands =
  let ctx = st.S.env.ctx in
  let ll = T.llvm_ty ctx ty in
  match kind with
  | Mir.Agg_tuple | Mir.Agg_array ->
      let elem_tys =
        match ty with
        | Hir.Ty_tuple elems -> elems
        | Hir.Ty_array (_, elem) -> List.map (fun _ -> elem) values
        | Hir.Ty_record fields -> List.map (fun (_, t, _) -> t) fields
        | _ -> List.map (fun (v : Mir.value) -> v.Mir.vty) values
      in
      List.fold_left
        (fun (agg, idx) ((v : Mir.value), op) ->
          let elem_ty =
            match List.nth_opt elem_tys idx with
            | Some t -> t
            | None -> v.Mir.vty
          in
          let converted = convert st v op elem_ty in
          (insert st ll agg (T.llvm_ty ctx elem_ty) converted idx, idx + 1))
        ("zeroinitializer", 0)
        (List.combine values operands)
      |> fst
  | Mir.Agg_record (_, field_names) ->
      let fields = Option.value (T.struct_fields ctx ty) ~default:[] in
      List.fold_left2
        (fun agg name (v, op) ->
          match T.field_index ctx ty name with
          | Some idx ->
              let fty =
                match List.nth_opt fields idx with
                | Some f -> f.Hir.fty
                | None -> Hir.Ty_invalid
              in
              let converted = convert st v op fty in
              insert st ll agg (T.llvm_ty ctx fty) converted idx
          | None -> agg)
        "zeroinitializer" field_names
        (List.combine values operands)
  | Mir.Agg_variant path -> (
      let idx = T.variant_index ctx ty path in
      let agg = insert st ll "zeroinitializer" "i32" (string_of_int idx) 0 in
      match operands with
      | [] -> agg
      | _ ->
          let slot = S.fresh st in
          S.line st (Printf.sprintf "  %s = alloca %s" slot ll);
          S.line st (Printf.sprintf "  store %s %s, ptr %s" ll agg slot);
          let payload = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = getelementptr %s, ptr %s, i64 0, i32 1"
               payload ll slot);
          let variant = match List.rev path with n :: _ -> n | [] -> "" in
          let fields = T.payload_fields ctx ty variant in
          let offset = ref 0 in
          List.iteri
            (fun i op ->
              let fty =
                match List.nth_opt fields i with
                | Some f -> f.Hir.fty
                | None -> (
                    match List.nth_opt values i with
                    | Some v -> v.Mir.vty
                    | None -> Hir.Ty_invalid)
              in
              let size, align = T.size_align ctx fty in
              offset := (!offset + align - 1) / align * align;
              let addr = S.fresh st in
              S.line st
                (Printf.sprintf "  %s = getelementptr i8, ptr %s, i64 %d" addr
                   payload !offset);
              offset := !offset + size;
              S.line st
                (Printf.sprintf "  store %s %s, ptr %s" (T.llvm_ty ctx fty) op
                   addr))
            operands;
          let r = S.fresh st in
          S.line st (Printf.sprintf "  %s = load %s, ptr %s" r ll slot);
          r)

let extract st (base : Mir.value) operand field result_ty =
  let ctx = st.S.env.ctx in
  let base_ll = T.llvm_ty ctx base.Mir.vty in
  match base.Mir.vty with
  | Hir.Ty_pointer inner | Hir.Ty_many_pointer inner -> (
      (* Auto-deref field access through a pointer (D-FUN-6). *)
      match T.field_index ctx inner field with
      | Some idx ->
          let addr = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = getelementptr %s, ptr %s, i64 0, i32 %d"
               addr (T.llvm_ty ctx inner) operand idx);
          let r = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = load %s, ptr %s" r (T.llvm_ty ctx result_ty)
               addr);
          r
      | None -> T.zero ctx result_ty)
  | _ -> (
      match T.field_index ctx base.Mir.vty field with
      | Some idx -> extract_idx st base_ll operand idx
      | None -> (
          (* Enum payload field, slice len/ptr, optional/error payload. *)
          match base.Mir.vty with
          | Hir.Ty_slice _ | Hir.Ty_str ->
              if field = "len" then extract_idx st base_ll operand 1
              else extract_idx st base_ll operand 0
          | Hir.Ty_optional _ | Hir.Ty_error_union _ ->
              extract_idx st base_ll operand 1
          | Hir.Ty_named _ ->
              (* Search variant payloads for the field. *)
              let variants =
                Option.value (T.enum_variants ctx base.Mir.vty) ~default:[]
              in
              let found =
                List.find_map
                  (fun variant ->
                    let rec go i = function
                      | [] -> None
                      | f :: rest ->
                          if f.Hir.fname = field then Some i
                          else go (i + 1) rest
                    in
                    go 0 variant.Hir.vpayload)
                  variants
              in
              let idx = Option.value found ~default:0 in
              let payload_offset =
                match
                  List.find_opt
                    (fun variant ->
                      List.exists
                        (fun f -> f.Hir.fname = field)
                        variant.Hir.vpayload)
                    variants
                with
                | Some variant ->
                    let rec go off = function
                      | [] -> off
                      | f :: _ when f.Hir.fname = field ->
                          let _, align = T.size_align ctx f.Hir.fty in
                          (off + align - 1) / align * align
                      | f :: rest ->
                          let size, align = T.size_align ctx f.Hir.fty in
                          go (((off + align - 1) / align * align) + size) rest
                    in
                    go 0 variant.Hir.vpayload
                | None -> 0
              in
              ignore idx;
              let slot = S.fresh st in
              S.line st (Printf.sprintf "  %s = alloca %s" slot base_ll);
              S.line st
                (Printf.sprintf "  store %s %s, ptr %s" base_ll operand slot);
              let payload = S.fresh st in
              S.line st
                (Printf.sprintf "  %s = getelementptr %s, ptr %s, i64 0, i32 1"
                   payload base_ll slot);
              let addr = S.fresh st in
              S.line st
                (Printf.sprintf "  %s = getelementptr i8, ptr %s, i64 %d" addr
                   payload payload_offset);
              let r = S.fresh st in
              S.line st
                (Printf.sprintf "  %s = load %s, ptr %s" r
                   (T.llvm_ty ctx result_ty) addr);
              r
          | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _
          | Hir.Ty_float _ | Hir.Ty_char | Hir.Ty_pointer _
          | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_array _
          | Hir.Ty_tuple _ | Hir.Ty_range _ | Hir.Ty_record _ | Hir.Ty_fn _
          | Hir.Ty_union _ | Hir.Ty_error | Hir.Ty_join_handle _
          | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
          | Hir.Ty_invalid ->
              T.zero ctx result_ty))

let rec leaf_eq st ty a b =
  let ctx = st.S.env.ctx in
  let ll = T.llvm_ty ctx ty in
  match ty with
  | Hir.Ty_tuple elems ->
      combine st
        (List.mapi
           (fun i elem ->
             leaf_eq st elem (extract_idx st ll a i) (extract_idx st ll b i))
           elems)
  | Hir.Ty_range elem ->
      combine st
        [
          leaf_eq st elem (extract_idx st ll a 0) (extract_idx st ll b 0);
          leaf_eq st elem (extract_idx st ll a 1) (extract_idx st ll b 1);
        ]
  | Hir.Ty_record fields ->
      combine st
        (List.mapi
           (fun i (_, elem, _) ->
             leaf_eq st elem (extract_idx st ll a i) (extract_idx st ll b i))
           fields)
  | Hir.Ty_array (Some n, elem) ->
      combine st
        (List.init n (fun i ->
             leaf_eq st elem (extract_idx st ll a i) (extract_idx st ll b i)))
  | Hir.Ty_optional inner ->
      combine st
        [
          leaf_eq st Hir.Ty_bool (extract_idx st ll a 0) (extract_idx st ll b 0);
          leaf_eq st inner (extract_idx st ll a 1) (extract_idx st ll b 1);
        ]
  | Hir.Ty_error_union (payload, _) ->
      combine st
        [
          leaf_eq st Hir.Ty_error (extract_idx st ll a 0)
            (extract_idx st ll b 0);
          leaf_eq st payload (extract_idx st ll a 1) (extract_idx st ll b 1);
        ]
  | Hir.Ty_literal _ -> leaf_eq st Hir.Ty_str a b
  | Hir.Ty_union members
    when List.for_all (function Hir.Ty_literal _ -> true | _ -> false) members
    ->
      leaf_eq st Hir.Ty_str a b
  | Hir.Ty_str | Hir.Ty_slice _ ->
      let aptr = extract_idx st ll a 0 in
      let bptr = extract_idx st ll b 0 in
      let alen = extract_idx st ll a 1 in
      let blen = extract_idx st ll b 1 in
      let len_eq = leaf_eq st (Hir.Ty_int Hir.Usize) alen blen in
      let cmp = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = call i32 @__va_memcmp(ptr %s, ptr %s, i64 %s)"
           cmp aptr bptr alen);
      let bytes_eq = S.fresh st in
      S.line st (Printf.sprintf "  %s = icmp eq i32 %s, 0" bytes_eq cmp);
      combine st [ len_eq; bytes_eq ]
  | Hir.Ty_named _ -> (
      match T.struct_fields ctx ty with
      | Some fields ->
          combine st
            (List.mapi
               (fun i f ->
                 leaf_eq st f.Hir.fty (extract_idx st ll a i)
                   (extract_idx st ll b i))
               fields)
      | None ->
          (* Enum: tag plus payload bytes (constructors zero-fill). *)
          let tag_eq =
            leaf_eq st Hir.Ty_error (extract_idx st ll a 0)
              (extract_idx st ll b 0)
          in
          let payload_size =
            match T.enum_variants ctx ty with
            | Some variants ->
                List.fold_left
                  (fun acc variant ->
                    max acc
                      (List.fold_left
                         (fun off f ->
                           let size, align = T.size_align ctx f.Hir.fty in
                           ((off + align - 1) / align * align) + size)
                         0 variant.Hir.vpayload))
                  0 variants
            | None -> 0
          in
          if payload_size = 0 then tag_eq
          else
            let payload_ty =
              Hir.Ty_array (Some payload_size, Hir.Ty_int Hir.U8)
            in
            combine st
              [
                tag_eq;
                leaf_eq st payload_ty (extract_idx st ll a 1)
                  (extract_idx st ll b 1);
              ])
  | Hir.Ty_float _ ->
      let r = S.fresh st in
      S.line st (Printf.sprintf "  %s = fcmp oeq %s %s, %s" r ll a b);
      r
  | Hir.Ty_void | Hir.Ty_never -> "true"
  | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_char | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_array _
  | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error | Hir.Ty_join_handle _
  | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      let r = S.fresh st in
      S.line st (Printf.sprintf "  %s = icmp eq %s %s, %s" r ll a b);
      r

and combine st = function
  | [] -> "true"
  | [ x ] -> x
  | x :: rest ->
      let y = combine st rest in
      let r = S.fresh st in
      S.line st (Printf.sprintf "  %s = and i1 %s, %s" r x y);
      r

let aggregate_eq st (v : Mir.value) a b negate =
  let eq = leaf_eq st v.Mir.vty a b in
  if not negate then eq
  else
    let r = S.fresh st in
    S.line st (Printf.sprintf "  %s = xor i1 %s, true" r eq);
    r
