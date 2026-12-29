open Va_base
open Va_hir
module B = Lower_hir_builder

let zero st ty span =
  B.emit_value st "zero" ty Mir.Prov_unknown (Mir.Zero ty) span

let const_int st n ty span =
  B.emit_value st "const" ty Mir.Prov_unknown
    (Mir.Const (Hir.Lit_int, string_of_int n))
    span

let is_error_ty = function
  | Hir.Ty_error -> true
  | Hir.Ty_named _ -> true
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_tuple _ | Hir.Ty_range _ | Hir.Ty_record _
  | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_join_handle _
  | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
  | Hir.Ty_invalid ->
      false

let coerce st v target span =
  if v.Mir.vty = target then v
  else
    match (target, v.Mir.vty) with
    | Hir.Ty_optional _, Hir.Ty_null ->
        B.emit_value st "none" target Mir.Prov_unknown (Mir.Make_optional None)
          span
    | Hir.Ty_optional inner, ty when ty = inner ->
        B.emit_value st "some" target v.Mir.vprov (Mir.Make_optional (Some v))
          span
    | Hir.Ty_error_union (payload, _), ty when ty = payload ->
        B.emit_value st "ok" target v.Mir.vprov
          (Mir.Make_error_union (v, false))
          span
    | payload, Hir.Ty_error_union (inner, _) when payload = inner ->
        B.emit_value st "unwrap" target v.Mir.vprov (Mir.Unwrap_error v) span
    | inner, Hir.Ty_optional payload when inner = payload ->
        B.emit_value st "unwrap" target v.Mir.vprov (Mir.Unwrap_optional v) span
    | Hir.Ty_error_union _, ty when is_error_ty ty ->
        B.emit_value st "err" target v.Mir.vprov
          (Mir.Make_error_union (v, true))
          span
    | Hir.Ty_slice _, Hir.Ty_array (Some n, _) ->
        let len = const_int st n (Hir.Ty_int Hir.Usize) span in
        let start = const_int st 0 (Hir.Ty_int Hir.Usize) span in
        (* The slice points into a frame slot holding the array copy, so
           it carries frame provenance and cannot escape (D-MEM-14).
           Static arrays keep static provenance. *)
        let base, prov =
          match v.Mir.vprov with
          | Mir.Prov_static -> (v, Mir.Prov_static)
          | _ when String.starts_with ~prefix:"init." st.B.fn_name ->
              (* Global initializer: codegen backs the slice with a
                 private global, so it is static, not frame. *)
              (v, Mir.Prov_static)
          | Mir.Prov_unknown | Mir.Prov_frame _ | Mir.Prov_backdrop_stack _ ->
              let slot = B.new_slot st "slice.tmp" v.Mir.vty span in
              B.emit st (Mir.Store (slot, v)) span;
              let prov = Mir.Prov_frame ("slice.tmp", st.B.depth) in
              let addr =
                B.emit_value st "slice.addr" (Hir.Ty_pointer v.Mir.vty) prov
                  (Mir.Addr_of slot) span
              in
              (addr, prov)
        in
        B.emit_value st "slice" target prov
          (Mir.Make_slice (base, start, len))
          span
    | Hir.Ty_slice _, Hir.Ty_str ->
        let len =
          B.emit_value st "len" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
            (Mir.Slice_len v) span
        in
        let start = const_int st 0 (Hir.Ty_int Hir.Usize) span in
        B.emit_value st "slice" target v.Mir.vprov
          (Mir.Make_slice (v, start, len))
          span
    | _ ->
        B.emit_value st "coerce" target v.Mir.vprov
          (Mir.Convert (v, target))
          span

let checked_binop st op ty =
  let open Va_syntax.Ast in
  match op with
  | Div | Rem | Shl | Shr -> true
  | Add | Sub | Mul -> (
      match (ty, st.B.target.Target.mode) with
      | Hir.Ty_int _, Target.Release_fast -> false
      | Hir.Ty_int _, _ -> true
      | _ -> false)
  | Add_wrap | Sub_wrap | Mul_wrap | Add_sat | Sub_sat | Mul_sat | Bit_and
  | Bit_xor | Bit_or | Eq | Not_eq | Lt | Le | Gt | Ge | And | Or ->
      false

let elem_ty_of = function
  | Hir.Ty_slice (elem, _) -> elem
  | Hir.Ty_array (_, elem) -> elem
  | Hir.Ty_pointer elem -> elem
  | Hir.Ty_many_pointer elem -> elem
  | Hir.Ty_sentinel_pointer (_, elem) -> elem
  | Hir.Ty_str -> Hir.Ty_int Hir.U8
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_named _ | Hir.Ty_optional _ | Hir.Ty_tuple _
  | Hir.Ty_range _ | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _
  | Hir.Ty_error_union _ | Hir.Ty_error | Hir.Ty_join_handle _
  | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
  | Hir.Ty_invalid ->
      Hir.Ty_int Hir.U8
