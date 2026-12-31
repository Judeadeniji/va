open Va_hir
open Va_mir
module T = Llvm_emit_type
module S = Llvm_emit_state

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

(* Conversion composes the way assignability does. A value that
   is not exactly an error union's payload is not automatically
   an error value: [T] reaching [?T | E] is a success that first
   becomes [?T]. Only an [enum(error)] (or the universal [error])
   tags the error side. *)
let rec resolve_alias ctx ty =
  match ty with
  | Hir.Ty_named path -> (
      match T.decl_of ctx path with
      | Some (Mir.Decl_alias (_, inner)) -> resolve_alias ctx inner
      | Some _ | None -> ty)
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _
  | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _
  | Hir.Ty_error | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      ty

let is_error_src ctx = function
  | Hir.Ty_error -> true
  | Hir.Ty_named path -> (
      List.mem path
        [
          [ "io"; "IoError" ];
          [ "mem"; "AllocError" ];
          [ "fs"; "FsError" ];
          [ "os"; "OsError" ];
          [ "thread"; "PanicError" ];
          [ "backdrop"; "BackdropError" ];
          [ "process"; "ProcessError" ];
        ]
      ||
      match T.decl_of ctx path with
      | Some (Mir.Decl_enum (_, _, true, _)) -> true
      | Some _ | None -> false)
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _
  | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _
  | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
  | Hir.Ty_type | Hir.Ty_invalid ->
      false

let rec coerces_to ctx src dst =
  let src = resolve_alias ctx src in
  let dst = resolve_alias ctx dst in
  if src = dst then true
  else
    match (src, dst) with
    | Hir.Ty_never, _ -> true
    | Hir.Ty_null, Hir.Ty_optional _ -> true
    | Hir.Ty_null, Hir.Ty_union members ->
        List.exists (coerces_to ctx src) members
    | Hir.Ty_optional inner, Hir.Ty_optional inner2 ->
        coerces_to ctx inner inner2
    | _, Hir.Ty_optional inner -> coerces_to ctx src inner
    | _, Hir.Ty_union members -> List.exists (coerces_to ctx src) members
    | Hir.Ty_union members, _ ->
        List.for_all (fun m -> coerces_to ctx m dst) members
    | Hir.Ty_error_union (success, set), Hir.Ty_error_union (success2, set2) ->
        coerces_to ctx success success2
        && (set2 = [] || List.for_all (fun e -> List.mem e set2) set)
    | _, Hir.Ty_error_union (success, set) -> (
        coerces_to ctx src success
        || is_error_src ctx src
           &&
           match src with
           | Hir.Ty_error -> set = []
           | Hir.Ty_named path -> set = [] || List.mem path set
           | _ -> false)
    | Hir.Ty_slice (elem, false), Hir.Ty_slice (elem2, true) -> elem = elem2
    | Hir.Ty_array (_, elem), Hir.Ty_slice (elem2, _) -> elem = elem2
    | Hir.Ty_str, Hir.Ty_slice (Hir.Ty_int Hir.U8, true) -> true
    | Hir.Ty_tuple xs, Hir.Ty_tuple ys when List.length xs = List.length ys ->
        List.for_all2 (coerces_to ctx) xs ys
    | Hir.Ty_named _, Hir.Ty_error -> is_error_src ctx src
    | _ -> false

let select st cond ty a b =
  let r = S.fresh st in
  S.line st
    (Printf.sprintf "  %s = select i1 %s, %s %s, %s %s" r cond ty a ty b);
  r

let rec convert st (v : Mir.value) operand target =
  let ctx = st.S.env.ctx in
  let src = resolve_alias ctx v.Mir.vty in
  let target = resolve_alias ctx target in
  let src_ll = T.llvm_ty ctx src in
  let dst_ll = T.llvm_ty ctx target in
  if src_ll = dst_ll then operand
  else
    match (src, target) with
    | _, Hir.Ty_void | _, Hir.Ty_never -> operand
    | Hir.Ty_void, _ | Hir.Ty_never, _ -> T.zero ctx target
    | Hir.Ty_null, Hir.Ty_optional _ -> T.zero ctx target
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
        if T.is_niche_optional ctx src then operand
        else extract_idx st src_ll operand 1
    | Hir.Ty_optional src_inner, Hir.Ty_optional inner ->
        (* Element widening (?[3]u8 to ?[]u8): convert the element,
           keep the present flag. Null stays null. *)
        let present =
          if T.is_niche_optional ctx src then (
            let r = S.fresh st in
            S.line st (Printf.sprintf "  %s = icmp ne ptr %s, null" r operand);
            r)
          else extract_idx st src_ll operand 0
        in
        let elem =
          if T.is_niche_optional ctx src then operand
          else extract_idx st src_ll operand 1
        in
        let some =
          if coerces_to ctx src_inner inner then
            let converted =
              convert st { v with Mir.vty = src_inner } elem inner
            in
            if T.is_niche_optional ctx target then converted
            else
              let agg = insert st dst_ll "zeroinitializer" "i1" "true" 0 in
              match inner with
              | Hir.Ty_void | Hir.Ty_never -> insert st dst_ll agg "i8" "0" 1
              | _ -> insert st dst_ll agg (T.llvm_ty ctx inner) converted 1
          else T.zero ctx target
        in
        select st present dst_ll some (T.zero ctx target)
    | _, Hir.Ty_optional inner -> (
        let inner_op =
          if src = inner then operand else convert st v operand inner
        in
        if T.is_niche_optional ctx target then inner_op
        else
          let agg = insert st dst_ll "zeroinitializer" "i1" "true" 0 in
          match inner with
          | Hir.Ty_void | Hir.Ty_never -> insert st dst_ll agg "i8" "0" 1
          | _ -> insert st dst_ll agg (T.llvm_ty ctx inner) inner_op 1)
    | Hir.Ty_error_union (payload, _), _ when payload = target ->
        extract_idx st src_ll operand 1
    | Hir.Ty_error_union (src_payload, _), Hir.Ty_error_union (payload, _) ->
        (* Payload widening (i32 | E to ?i32 | E): convert the
           payload, keep the tag. An error stays the same error. *)
        let tag = extract_idx st src_ll operand 0 in
        let elem = extract_idx st src_ll operand 1 in
        (* Error propagation converts a whole union whose payload
           types are unrelated ([*]u8 | E] returned as [str | E]
           on the error path). The payload is never read there;
           do not construct it. *)
        let ok =
          if coerces_to ctx src_payload payload then
            let converted =
              convert st { v with Mir.vty = src_payload } elem payload
            in
            match payload with
            | Hir.Ty_void | Hir.Ty_never ->
                insert st dst_ll "zeroinitializer" "i8" "0" 1
            | _ ->
                insert st dst_ll "zeroinitializer" (T.llvm_ty ctx payload)
                  converted 1
          else "zeroinitializer"
        in
        let err = insert st dst_ll "zeroinitializer" "i32" tag 0 in
        let is_err = S.fresh st in
        S.line st (Printf.sprintf "  %s = icmp ne i32 %s, 0" is_err tag);
        select st is_err dst_ll err ok
    | _, Hir.Ty_error_union (payload, _) ->
        if coerces_to ctx src payload then
          (* Success: convert to the payload first ([T] becomes
             [?T]), then tag 0. *)
          let converted =
            if src = payload then operand else convert st v operand payload
          in
          match payload with
          | Hir.Ty_void | Hir.Ty_never ->
              insert st dst_ll "zeroinitializer" "i8" "0" 1
          | _ ->
              insert st dst_ll "zeroinitializer" (T.llvm_ty ctx payload)
                converted 1
        else
          (* Error value into union: tag = global base + discriminant
             + 1, so merged error sets stay distinguishable. *)
          let tag = error_tag_of st v operand in
          let base =
            match src with
            | Hir.Ty_named path -> T.error_tag_base ctx (Mir.decl_key path)
            | _ -> 0
          in
          let tag1 = S.fresh st in
          S.line st (Printf.sprintf "  %s = add i32 %s, %d" tag1 tag (base + 1));
          insert st dst_ll "zeroinitializer" "i32" tag1 0
    | Hir.Ty_error_union _, Hir.Ty_named path ->
        (* Narrowed error value: tag - base - 1 is the discriminant. *)
        let tag = extract_idx st src_ll operand 0 in
        let disc = S.fresh st in
        S.line st
          (Printf.sprintf "  %s = sub i32 %s, %d" disc tag
             (T.error_tag_base ctx (Mir.decl_key path) + 1));
        insert st dst_ll "zeroinitializer" "i32" disc 0
    | Hir.Ty_error_union _, Hir.Ty_error -> extract_idx st src_ll operand 0
    | Hir.Ty_named _, Hir.Ty_error ->
        let tag = error_tag_of st v operand in
        let base =
          match src with
          | Hir.Ty_named path -> T.error_tag_base ctx (Mir.decl_key path)
          | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _
          | Hir.Ty_float _ | Hir.Ty_char | Hir.Ty_str | Hir.Ty_optional _
          | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
          | Hir.Ty_slice _ | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _
          | Hir.Ty_range _ | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _
          | Hir.Ty_error_union _ | Hir.Ty_error | Hir.Ty_join_handle _
          | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
          | Hir.Ty_invalid ->
              0
        in
        let r = S.fresh st in
        S.line st (Printf.sprintf "  %s = add i32 %s, %d" r tag (base + 1));
        r
    | Hir.Ty_named _, Hir.Ty_int _ when T.enum_variants ctx src <> None ->
        (* Enum to integer is the discriminant tag, extracted and
           resized. Loading the aggregate as a wider integer would
           read padding bytes. *)
        let tag = extract_idx st src_ll operand 0 in
        let db = Option.value (T.int_bits ctx target) ~default:32 in
        if db = 32 then tag
        else
          let r = S.fresh st in
          let op =
            if db < 32 then "trunc"
            else if T.is_signed_int target then "sext"
            else "zext"
          in
          S.line st (Printf.sprintf "  %s = %s i32 %s to %s" r op tag dst_ll);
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
  | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _
  | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _
  | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
  | Hir.Ty_type | Hir.Ty_invalid ->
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
  match (kind, ty) with
  | _, Hir.Ty_vec (lane, _) ->
      List.fold_left
        (fun (agg, idx) ((v : Mir.value), op) ->
          let converted = convert st v op lane in
          let r = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = insertelement %s %s, %s %s, i32 %d" r ll agg
               (T.llvm_ty ctx lane) converted idx);
          (r, idx + 1))
        ("zeroinitializer", 0)
        (List.combine values operands)
      |> fst
  | Mir.Agg_tuple, _ | Mir.Agg_array, _ ->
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
  | Mir.Agg_record (_, field_names), _ ->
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
  | Mir.Agg_variant path, _ -> (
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
          | Hir.Ty_optional _ when T.is_niche_optional ctx base.Mir.vty ->
              operand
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
          | Hir.Ty_union members -> (
              (* Common field of an untagged union: read it from
                 whichever member the tag selects. *)
              let slot = S.fresh st in
              S.line st (Printf.sprintf "  %s = alloca %s" slot base_ll);
              S.line st
                (Printf.sprintf "  store %s %s, ptr %s" base_ll operand slot);
              let tag_ptr = S.fresh st in
              S.line st
                (Printf.sprintf "  %s = getelementptr %s, ptr %s, i64 0, i32 0"
                   tag_ptr base_ll slot);
              let tag = S.fresh st in
              S.line st (Printf.sprintf "  %s = load i32, ptr %s" tag tag_ptr);
              let payload = S.fresh st in
              S.line st
                (Printf.sprintf "  %s = getelementptr %s, ptr %s, i64 0, i32 1"
                   payload base_ll slot);
              let per_member =
                List.mapi
                  (fun i member ->
                    let member_ll = T.llvm_ty ctx member in
                    let mv = S.fresh st in
                    S.line st
                      (Printf.sprintf "  %s = load %s, ptr %s" mv member_ll
                         payload);
                    let fv =
                      match T.field_index ctx member field with
                      | Some idx -> extract_idx st member_ll mv idx
                      | None -> T.zero ctx result_ty
                    in
                    let converted =
                      if T.llvm_ty ctx result_ty = member_ll then fv
                      else
                        convert st
                          { base with Mir.vty = result_ty }
                          fv result_ty
                    in
                    (i, converted))
                  members
              in
              match per_member with
              | [] -> T.zero ctx result_ty
              | [ (_, only) ] -> only
              | first :: rest ->
                  List.fold_left
                    (fun acc (i, value) ->
                      let is_tag = S.fresh st in
                      S.line st
                        (Printf.sprintf "  %s = icmp eq i32 %s, %d" is_tag tag i);
                      let r = S.fresh st in
                      S.line st
                        (Printf.sprintf "  %s = select i1 %s, %s %s, %s %s" r
                           is_tag (T.llvm_ty ctx result_ty) value
                           (T.llvm_ty ctx result_ty) acc);
                      r)
                    (snd first) rest)
          | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _
          | Hir.Ty_float _ | Hir.Ty_char | Hir.Ty_pointer _
          | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_array _
          | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _ | Hir.Ty_record _
          | Hir.Ty_fn _ | Hir.Ty_error | Hir.Ty_join_handle _ | Hir.Ty_literal _
          | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
              T.zero ctx result_ty))

let unescape_string = Llvm_emit_const.unescape_string
let const_operand = Llvm_emit_const.const_operand
let aggregate_eq = Llvm_emit_eq.aggregate_eq
