open Va_base
open Va_hir
module B = Lower_hir_builder

let zero st ty span =
  B.emit_value st "zero" ty Mir.Prov_unknown (Mir.Zero ty) span

let const_int st n ty span =
  B.emit_value st "const" ty Mir.Prov_unknown
    (Mir.Const (Hir.Lit_int, string_of_int n))
    span

(* Coercion must compose the way assignability does: a plain [T]
   reaches [?T | E] by first becoming [?T], an array reaches
   [?[]u8 | E] through the slice and the optional, and so on.
   Treating any value that is not exactly the payload as an error
   value mis-tags every such success as an error. *)

let decl_of st path =
  let key = Mir.decl_key path in
  List.find_opt
    (fun d ->
      (match d with
        | Mir.Decl_struct (n, _, _, _)
        | Mir.Decl_enum (n, _, _, _)
        | Mir.Decl_alias (n, _) ->
            n)
      = key)
    st.B.decls

let rec resolve_alias st ty =
  match ty with
  | Hir.Ty_named path -> (
      match decl_of st path with
      | Some (Mir.Decl_alias (_, inner)) -> resolve_alias st inner
      | Some _ | None -> ty)
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _
  | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _
  | Hir.Ty_error | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      ty

let stdlib_error_enums =
  [
    [ "io"; "IoError" ];
    [ "mem"; "AllocError" ];
    [ "fs"; "FsError" ];
    [ "os"; "OsError" ];
    [ "thread"; "PanicError" ];
    [ "backdrop"; "BackdropError" ];
    [ "process"; "ProcessError" ];
  ]

(* Only an [enum(error)] is an error value. A struct or ordinary
   enum that merely is not the payload is a success value on its
   way to the payload type, never an error. *)
let is_error_ty st = function
  | Hir.Ty_error -> true
  | Hir.Ty_named path -> (
      List.mem path stdlib_error_enums
      ||
      match decl_of st path with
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

(* Structural mirror of the typechecker's assignability, for the
   shapes lowering can compose. Anything outside these shapes
   falls through to a plain [Convert]. *)
let rec coerces_to st src dst =
  let src = resolve_alias st src in
  let dst = resolve_alias st dst in
  if src = dst then true
  else
    match (src, dst) with
    | Hir.Ty_never, _ -> true
    | Hir.Ty_null, Hir.Ty_optional _ -> true
    | Hir.Ty_null, Hir.Ty_union members ->
        List.exists (coerces_to st src) members
    | Hir.Ty_optional inner, Hir.Ty_optional inner2 ->
        coerces_to st inner inner2
    | _, Hir.Ty_optional inner -> coerces_to st src inner
    | _, Hir.Ty_union members -> List.exists (coerces_to st src) members
    | Hir.Ty_union members, _ ->
        List.for_all (fun m -> coerces_to st m dst) members
    | Hir.Ty_error_union (success, set), Hir.Ty_error_union (success2, set2) ->
        coerces_to st success success2
        && (set2 = [] || List.for_all (fun e -> List.mem e set2) set)
    | _, Hir.Ty_error_union (success, set) -> (
        coerces_to st src success
        || is_error_ty st src
           &&
           match src with
           | Hir.Ty_error -> set = []
           | Hir.Ty_named path -> set = [] || List.mem path set
           | _ -> false)
    | Hir.Ty_slice (elem, false), Hir.Ty_slice (elem2, true) -> elem = elem2
    | Hir.Ty_array (_, elem), Hir.Ty_slice (elem2, _) -> elem = elem2
    | Hir.Ty_str, Hir.Ty_slice (Hir.Ty_int Hir.U8, true) -> true
    | Hir.Ty_tuple xs, Hir.Ty_tuple ys when List.length xs = List.length ys ->
        List.for_all2 (coerces_to st) xs ys
    | Hir.Ty_named _, Hir.Ty_error -> is_error_ty st src
    | _ -> false

let rec coerce st v target span =
  if v.Mir.vty = target then v
  else
    match (resolve_alias st target, resolve_alias st v.Mir.vty) with
    | Hir.Ty_optional _, Hir.Ty_null ->
        B.emit_value st "none" target Mir.Prov_unknown (Mir.Make_optional None)
          span
    | Hir.Ty_optional inner, ty when ty = inner ->
        B.emit_value st "some" target v.Mir.vprov (Mir.Make_optional (Some v))
          span
    | Hir.Ty_optional inner, Hir.Ty_optional _ ->
        (* Widening the element type (?[3]u8 to ?[]u8): presence
           must survive, so this stays a [Convert] and codegen
           selects on the present flag. *)
        B.emit_value st "coerce" target v.Mir.vprov
          (Mir.Convert (v, target))
          span
    | Hir.Ty_optional inner, ty when coerces_to st ty inner ->
        let mv = coerce st v inner span in
        B.emit_value st "some" target mv.Mir.vprov (Mir.Make_optional (Some mv))
          span
    | Hir.Ty_error_union (payload, _), ty when ty = payload ->
        B.emit_value st "ok" target v.Mir.vprov
          (Mir.Make_error_union (v, false))
          span
    | payload, Hir.Ty_error_union (inner, _) when payload = inner ->
        B.emit_value st "unwrap" target v.Mir.vprov (Mir.Unwrap_error v) span
    | inner, Hir.Ty_optional payload when inner = payload ->
        B.emit_value st "unwrap" target v.Mir.vprov (Mir.Unwrap_optional v) span
    | Hir.Ty_error_union (payload, _), ty
      when (match ty with Hir.Ty_error_union _ -> false | _ -> true)
           && coerces_to st ty payload ->
        (* Success value that still needs a step to become the
           payload: [T] to [?T | E], an array to [?[]u8 | E],
           [null] to [?T | E]. Convert to the payload first, then
           tag success. Payload wins over the error reading, the
           same order assignability uses. *)
        let mv = coerce st v payload span in
        B.emit_value st "ok" target mv.Mir.vprov
          (Mir.Make_error_union (mv, false))
          span
    | Hir.Ty_error_union (_, set), ty
      when is_error_ty st ty
           ||
           match ty with
           | Hir.Ty_named path -> List.mem path set
           | _ -> false ->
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
    | Hir.Ty_union members, ty -> (
        (* A value that first needs a member conversion (an array
           becoming the slice member, a plain [T] becoming the
           [?T] member) converts to that member first, so
           provenance and layout stay correct. *)
        let member = List.find_opt (fun m -> coerces_to st ty m) members in
        match member with
        | Some m ->
            let mv = coerce st v m span in
            B.emit_value st "coerce" target mv.Mir.vprov
              (Mir.Convert (mv, target))
              span
        | None ->
            B.emit_value st "coerce" target v.Mir.vprov
              (Mir.Convert (v, target))
              span)
    | _ ->
        B.emit_value st "coerce" target v.Mir.vprov
          (Mir.Convert (v, target))
          span

(* Plain integer arithmetic is checked in every build mode
   (decision 0091): build modes change optimization and diagnostics,
   never the meaning of +, -, *. Wrapping and saturating operators
   are explicit in the source. *)
let checked_binop op ty =
  let open Va_syntax.Ast in
  match op with
  | Div | Rem | Shl | Shr -> true
  | Add | Sub | Mul -> (
      match ty with
      | Hir.Ty_int _ | Hir.Ty_vec (Hir.Ty_int _, _) -> true
      | _ -> false)
  | Add_wrap | Sub_wrap | Mul_wrap | Add_sat | Sub_sat | Mul_sat | Bit_and
  | Bit_xor | Bit_or | Eq | Not_eq | Lt | Le | Gt | Ge | And | Or | Is_type ->
      false

let elem_ty_of = function
  | Hir.Ty_slice (elem, _) -> elem
  | Hir.Ty_array (_, elem) -> elem
  | Hir.Ty_vec (elem, _) -> elem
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

(* Runtime tag test for a union member: general unions compare the
   member index tag, error unions compare against the error tag, and
   optionals test presence. *)
let rec union_member_test st (v : Mir.value) member span =
  let bool_value name desc =
    B.emit_value st name Hir.Ty_bool Mir.Prov_unknown desc span
  in
  let both a b =
    bool_value "is_type_both" (Mir.Binary (Va_syntax.Ast.And, a, b, false))
  in
  match v.Mir.vty with
  | Hir.Ty_union members when List.exists (fun m -> m = member) members ->
      let idx =
        let rec go i = function
          | [] -> 0
          | m :: rest -> if m = member then i else go (i + 1) rest
        in
        go 0 members
      in
      bool_value "is_type"
        (Mir.Discriminant (v, [ "$union"; string_of_int idx ]))
  | Hir.Ty_union members -> (
      (* Member of a nested layer, e.g. [i32] inside [(?i32 | E) | str]:
         test the containing member, then its payload. Extraction is
         representation-only; the tag test gates the answer. *)
      match
        List.find_opt
          (fun m ->
            match m with
            | Hir.Ty_error_union (success, _) ->
                success = member
                ||
                (match success with
                | Hir.Ty_optional inner -> inner = member
                | _ -> false)
            | Hir.Ty_optional inner -> inner = member
            | _ -> false)
          members
      with
      | Some containing ->
          let tag = union_member_test st v containing span in
          let payload =
            B.emit_value st "is_type_payload" containing Mir.Prov_unknown
              (Mir.Convert (v, containing))
              span
          in
          both tag (union_member_test st payload member span)
      | None ->
          bool_value "is_type" (Mir.Const (Hir.Lit_bool, "false")))
  | Hir.Ty_error_union (success, set) ->
      let is_error = bool_value "is_error" (Mir.Is_error v) in
      if member = success then
        bool_value "is_success" (Mir.Unary (Va_syntax.Ast.Not, is_error))
      else if
        member = Hir.Ty_error
        || List.exists (fun path -> Hir.Ty_named path = member) set
      then is_error
      else
        (* [v is i32] on [?i32 | E]: not an error, and the success
           payload passes the inner test. *)
        let not_error =
          bool_value "is_success" (Mir.Unary (Va_syntax.Ast.Not, is_error))
        in
        let payload =
          B.emit_value st "is_type_payload" success Mir.Prov_unknown
            (Mir.Unwrap_error v)
            span
        in
        both not_error (union_member_test st payload member span)
  | Hir.Ty_optional inner ->
      let is_null = bool_value "is_null" (Mir.Is_null v) in
      if member = Hir.Ty_null then is_null
      else if member = inner then
        bool_value "is_present" (Mir.Unary (Va_syntax.Ast.Not, is_null))
      else
        let present =
          bool_value "is_present" (Mir.Unary (Va_syntax.Ast.Not, is_null))
        in
        let payload =
          B.emit_value st "is_type_payload" inner Mir.Prov_unknown
            (Mir.Unwrap_optional v)
            span
        in
        both present (union_member_test st payload member span)
  | _ ->
      bool_value "is_type"
        (Mir.Const (Hir.Lit_bool, if v.Mir.vty = member then "true" else "false"))
