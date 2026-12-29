open Va_hir
open Va_mir
module T = Llvm_emit_type
module S = Llvm_emit_state

let extract_idx st ty agg idx =
  let r = S.fresh st in
  S.line st (Printf.sprintf "  %s = extractvalue %s %s, %d" r ty agg idx);
  r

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
  | Hir.Ty_optional _ when T.is_niche_optional ctx ty ->
      let r = S.fresh st in
      S.line st (Printf.sprintf "  %s = icmp eq ptr %s, %s" r a b);
      r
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
      (* Compare zero bytes when lengths differ: the shorter side
         may be an absent optional or an error payload with a null
         pointer, which must never be read. *)
      let cmp_len = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = select i1 %s, i64 %s, i64 0" cmp_len len_eq alen);
      let cmp = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = call i32 @__va_memcmp(ptr %s, ptr %s, i64 %s)"
           cmp aptr bptr cmp_len);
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
  | Hir.Ty_vec _ | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error
  | Hir.Ty_join_handle _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
  | Hir.Ty_invalid ->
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
