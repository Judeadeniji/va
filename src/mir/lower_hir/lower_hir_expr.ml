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

let rec lower_expr ops st (e : Hir.expr) : Mir.value =
  let v = lower_expr_raw ops st e in
  (* Narrowed reads: HIR type is the success/inner type while the slot
     still holds the union/optional representation. *)
  match (v.Mir.vty, e.Hir.ety) with
  | Hir.Ty_error_union (payload, _), ty when ty = payload ->
      B.emit_value st "unwrap" ty v.Mir.vprov (Mir.Unwrap_error v) e.Hir.espan
  | Hir.Ty_optional inner, ty when ty = inner ->
      B.emit_value st "unwrap" ty v.Mir.vprov (Mir.Unwrap_optional v)
        e.Hir.espan
  | _ -> v

and lower_expr_raw ops st (e : Hir.expr) : Mir.value =
  let span = e.Hir.espan in
  match e.Hir.edesc with
  | Hir.Expr_literal (kind, text) ->
      B.emit_value st "lit" e.Hir.ety Mir.Prov_unknown
        (Mir.Const (kind, text))
        span
  | Hir.Expr_null ->
      B.emit_value st "null" e.Hir.ety Mir.Prov_unknown Mir.Null span
  | Hir.Expr_name path -> lower_name ops st e path
  | Hir.Expr_dot_shorthand name ->
      B.emit_value st "variant" e.Hir.ety Mir.Prov_unknown
        (Mir.Aggregate (Mir.Agg_variant [ name ], []))
        span
  | Hir.Expr_unary (op, operand) -> lower_unary ops st e op operand
  | Hir.Expr_binary (op, lhs, rhs) -> lower_binary ops st e op lhs rhs
  | Hir.Expr_range (lo, hi, inclusive) ->
      let lo_v =
        match lo with
        | Some x -> lower_expr ops st x
        | None -> const_int st 0 (Hir.Ty_int Hir.Usize) span
      in
      let hi_v =
        match hi with
        | Some x -> lower_expr ops st x
        | None -> const_int st 0 (Hir.Ty_int Hir.Usize) span
      in
      B.emit_value st "range" e.Hir.ety Mir.Prov_unknown
        (Mir.Make_range (lo_v, hi_v, inclusive))
        span
  | Hir.Expr_call (kind, callee, args) -> lower_call ops st e kind callee args
  | Hir.Expr_field (base, field) -> lower_field ops st e base field
  | Hir.Expr_tuple_index (base, index) ->
      let bv = lower_expr ops st base in
      B.emit_value st "elem" e.Hir.ety bv.Mir.vprov
        (Mir.Extract (bv, string_of_int index))
        span
  | Hir.Expr_index (base, index) ->
      let addr = index_addr ops st base index span in
      B.emit_value st "load" e.Hir.ety (prov_of_base ops st base)
        (Mir.Load_ptr addr) span
  | Hir.Expr_slice (base, lo, hi, inclusive) ->
      lower_slice ops st e base lo hi inclusive
  | Hir.Expr_propagate inner -> lower_propagate ops st e inner
  | Hir.Expr_unwrap_optional inner ->
      let v = lower_expr ops st inner in
      B.emit_value st "unwrap" e.Hir.ety v.Mir.vprov (Mir.Unwrap_optional v)
        span
  | Hir.Expr_list elems ->
      let values = List.map (lower_expr ops st) elems in
      let kind =
        match e.Hir.ety with
        | Hir.Ty_tuple _ | Hir.Ty_range _ -> Mir.Agg_tuple
        | _ -> Mir.Agg_array
      in
      let agg_ty =
        match e.Hir.ety with
        | Hir.Ty_slice (elem, _) -> Hir.Ty_array (Some (List.length elems), elem)
        | t -> t
      in
      let agg =
        B.emit_value st "agg" agg_ty Mir.Prov_unknown
          (Mir.Aggregate (kind, values))
          span
      in
      coerce st agg e.Hir.ety span
  | Hir.Expr_record (path, fields) ->
      let field_tys =
        match e.Hir.ety with
        | Hir.Ty_record declared ->
            List.map
              (fun (name, _) ->
                match List.find_opt (fun (n, _, _) -> n = name) declared with
                | Some (_, t, _) -> Some t
                | None -> None)
              fields
        | Hir.Ty_named named -> (
            match Mir.decl_fields st.B.decls named with
            | Some tys when List.length tys = List.length fields ->
                (* Declared order may differ from literal order; map by
                   field name through the struct decl. *)
                let declared =
                  List.find_map
                    (function
                      | Mir.Decl_struct (n, fs, _)
                        when n
                             =
                             match List.rev named with
                             | last :: _ -> last
                             | [] -> "" ->
                          Some fs
                      | Mir.Decl_struct _ | Mir.Decl_enum _ | Mir.Decl_alias _
                        ->
                          None)
                    st.B.decls
                in
                ignore tys;
                List.map
                  (fun (name, _) ->
                    match declared with
                    | Some fs -> (
                        match
                          List.find_opt
                            (fun (f : Hir.field) -> f.Hir.fname = name)
                            fs
                        with
                        | Some f -> Some f.Hir.fty
                        | None -> None)
                    | None -> None)
                  fields
            | _ -> List.map (fun _ -> None) fields)
        | _ -> List.map (fun _ -> None) fields
      in
      let values =
        List.map2
          (fun (_, fe) ty ->
            let v = lower_expr ops st fe in
            match ty with Some t -> coerce st v t span | None -> v)
          fields field_tys
      in
      B.emit_value st "record" e.Hir.ety Mir.Prov_unknown
        (Mir.Aggregate (Mir.Agg_record (path, List.map fst fields), values))
        span
  | Hir.Expr_block block -> ops.B.block_value st block
  | Hir.Expr_if _ | Hir.Expr_switch _ | Hir.Expr_while _ -> ops.B.control st e
  | Hir.Expr_closure (fn_ty, params, captures, body) ->
      let name = ops.B.lift_closure st fn_ty params captures body span in
      let capture_values =
        List.map
          (fun (cname, cty) ->
            lower_expr ops st
              { Hir.edesc = Hir.Expr_name [ cname ]; ety = cty; espan = span })
          captures
      in
      B.emit_value st "closure" e.Hir.ety Mir.Prov_unknown
        (Mir.Closure (name, capture_values))
        span
  | Hir.Expr_intrinsic (name, ty_arg, field, args) ->
      let values = List.map (lower_expr ops st) args in
      let prov =
        (* Only @ptr_cast preserves provenance; loads/casts produce
           fresh values that do not alias the frame slot. *)
        match (name, values) with
        | "ptr_cast", v :: _ -> v.Mir.vprov
        | _ -> Mir.Prov_unknown
      in
      B.emit_value st "intrinsic" e.Hir.ety prov
        (Mir.Intrinsic (name, ty_arg, field, values))
        span
  | Hir.Expr_type _ -> zero st e.Hir.ety span
  | Hir.Expr_unsafe block -> ops.B.block_value st block
  | Hir.Expr_comptime block -> ops.B.block_value st block
  | Hir.Expr_asm (template, operands) ->
      let clobbers, values =
        List.fold_left
          (fun (clobbers, values) (oe, role) ->
            if role = "clobbers" then
              match oe.Hir.edesc with
              | Hir.Expr_literal (Hir.Lit_string, text) ->
                  let text =
                    if
                      String.length text >= 2
                      && text.[0] = '"'
                      && text.[String.length text - 1] = '"'
                    then String.sub text 1 (String.length text - 2)
                    else text
                  in
                  (text :: clobbers, values)
              | _ -> (clobbers, values)
            else (clobbers, (lower_expr ops st oe, role) :: values))
          ([], []) operands
      in
      B.emit_value st "asm" e.Hir.ety Mir.Prov_unknown
        (Mir.Asm (template, List.rev values, List.rev clobbers))
        span
  | Hir.Expr_unreachable ->
      B.cleanup_then ops st ~error:false ~entries:(B.defer_snapshot st)
        (Mir.Trap Mir.Trap_unreachable) span;
      B.ensure_open st span;
      zero st e.Hir.ety span
  | Hir.Expr_invalid -> zero st e.Hir.ety span

and prov_of_base _ops _st _base = Mir.Prov_unknown

and lower_name _ops st e path =
  let span = e.Hir.espan in
  match path with
  | [ name ] -> (
      match B.lookup st name with
      | Some slot -> (
          let loaded =
            B.emit_value st name slot.Mir.sty Mir.Prov_unknown (Mir.Load slot)
              span
          in
          (* Narrowing (D-ERR-3): HIR retypes the name in each branch;
             extract the payload/tag from the union slot here. *)
          if slot.Mir.sty = e.Hir.ety then loaded
          else
            match (slot.Mir.sty, e.Hir.ety) with
            | Hir.Ty_error_union (payload, _), t when t = payload ->
                B.emit_value st name t Mir.Prov_unknown
                  (Mir.Unwrap_error loaded) span
            | Hir.Ty_optional inner, t when t = inner ->
                B.emit_value st name t Mir.Prov_unknown
                  (Mir.Unwrap_optional loaded) span
            | _ ->
                B.emit_value st name e.Hir.ety Mir.Prov_unknown
                  (Mir.Convert (loaded, e.Hir.ety))
                  span)
      | None ->
          if List.mem name st.B.fn_names then
            B.emit_value st name e.Hir.ety Mir.Prov_static (Mir.Fn_ref path)
              span
          else if List.mem name st.B.global_names then
            let addr =
              B.emit_value st name (Hir.Ty_pointer e.Hir.ety) Mir.Prov_static
                (Mir.Global_ref path) span
            in
            B.emit_value st name e.Hir.ety Mir.Prov_unknown (Mir.Load_ptr addr)
              span
          else
            B.emit_value st name e.Hir.ety Mir.Prov_unknown
              (Mir.Aggregate (Mir.Agg_variant path, []))
              span)
  | [ "builtin"; "compiler_version" ] ->
      B.emit_value st "compiler_version" Hir.Ty_str Mir.Prov_static
        (Mir.Const (Hir.Lit_string, "\"0.1.0\""))
        span
  | _ -> (
      match e.Hir.ety with
      | Hir.Ty_fn _ ->
          B.emit_value st "fn" e.Hir.ety Mir.Prov_static (Mir.Fn_ref path) span
      | Hir.Ty_module _ -> zero st e.Hir.ety span
      | Hir.Ty_type -> zero st e.Hir.ety span
      | _ ->
          B.emit_value st "variant" e.Hir.ety Mir.Prov_unknown
            (Mir.Aggregate (Mir.Agg_variant path, []))
            span)

and addr_of_expr ops st (e : Hir.expr) : Mir.value option =
  let span = e.Hir.espan in
  match e.Hir.edesc with
  | Hir.Expr_name [ name ] -> (
      match B.lookup st name with
      | Some slot ->
          Some
            (B.emit_value st ("addr." ^ name) (Hir.Ty_pointer e.Hir.ety)
               (Mir.Prov_frame (name, slot.Mir.sdepth))
               (Mir.Addr_of slot) span)
      | None ->
          if List.mem name st.B.global_names then
            Some
              (B.emit_value st ("addr." ^ name) (Hir.Ty_pointer e.Hir.ety)
                 Mir.Prov_static (Mir.Global_ref [ name ]) span)
          else None)
  | Hir.Expr_field (base, field) -> (
      let base_addr =
        match base.Hir.ety with
        | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ ->
            Some (lower_expr ops st base)
        | _ -> addr_of_expr ops st base
      in
      match base_addr with
      | Some base_addr ->
          Some
            (B.emit_value st "field.addr" (Hir.Ty_pointer e.Hir.ety)
               base_addr.Mir.vprov
               (Mir.Field_addr (base_addr, field))
               span)
      | None -> None)
  | Hir.Expr_index (base, index) -> Some (index_addr ops st base index span)
  | Hir.Expr_unary (Va_syntax.Ast.Deref, operand) ->
      Some (lower_expr ops st operand)
  | _ -> None

and elem_ty_of = function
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

and index_addr ops st base index span =
  (* Array places index through their real address so writes alias the
     slot; slices/str/pointers index through the base pointer. *)
  let bv =
    match base.Hir.ety with
    | Hir.Ty_array _ -> (
        match addr_of_expr ops st base with
        | Some addr -> addr
        | None -> lower_expr ops st base)
    | _ -> lower_expr ops st base
  in
  let iv = lower_expr ops st index in
  (match base.Hir.ety with
  | Hir.Ty_slice _ | Hir.Ty_str ->
      let len =
        B.emit_value st "len" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
          (Mir.Slice_len bv) span
      in
      B.emit st (Mir.Bounds_check (iv, len)) span
  | Hir.Ty_array (Some n, _) ->
      let len = const_int st n (Hir.Ty_int Hir.Usize) span in
      B.emit st (Mir.Bounds_check (iv, len)) span
  | _ -> ());
  B.emit_value st "index.addr"
    (Hir.Ty_pointer (elem_ty_of base.Hir.ety))
    bv.Mir.vprov
    (Mir.Index_addr (bv, iv))
    span

and lower_unary ops st e op operand =
  let span = e.Hir.espan in
  match op with
  | Va_syntax.Ast.Addr -> (
      match addr_of_expr ops st operand with
      | Some addr -> addr
      | None ->
          let v = lower_expr ops st operand in
          let slot = B.new_slot st "addr.tmp" operand.Hir.ety span in
          B.emit st (Mir.Store (slot, v)) span;
          B.emit_value st "addr" e.Hir.ety
            (Mir.Prov_frame ("addr.tmp", st.B.depth))
            (Mir.Addr_of slot) span)
  | Va_syntax.Ast.Deref ->
      let v = lower_expr ops st operand in
      B.emit_value st "deref" e.Hir.ety Mir.Prov_unknown (Mir.Load_ptr v) span
  | Va_syntax.Ast.Neg | Va_syntax.Ast.Not | Va_syntax.Ast.Bit_not ->
      let v = lower_expr ops st operand in
      let checked =
        match (op, e.Hir.ety) with
        | Va_syntax.Ast.Neg, Hir.Ty_int _ -> true
        | _ -> false
      in
      if checked then
        B.emit_value st "neg" e.Hir.ety Mir.Prov_unknown
          (Mir.Binary (Va_syntax.Ast.Sub, const_int st 0 e.Hir.ety span, v, true))
          span
      else
        B.emit_value st "unary" e.Hir.ety Mir.Prov_unknown
          (Mir.Unary (op, v))
          span

and lower_binary ops st e op lhs rhs =
  let span = e.Hir.espan in
  match (op, lhs.Hir.ety) with
  | Va_syntax.Ast.And, _ ->
      let lv = lower_expr ops st lhs in
      let rhs_block = B.new_block st "and.rhs" [] in
      let join_param =
        B.fresh_value st "and" Hir.Ty_bool span Mir.Prov_unknown
      in
      let join = B.new_block st "and.join" [ join_param ] in
      let false_v =
        B.emit_value st "false" Hir.Ty_bool Mir.Prov_unknown
          (Mir.Const (Hir.Lit_bool, "false"))
          span
      in
      B.terminate st
        (Mir.Branch (lv, rhs_block.B.bid, [], join.B.bid, [ false_v ]))
        span;
      B.switch_to st rhs_block;
      let rv = lower_expr ops st rhs in
      B.jump_to st join [ rv ] span;
      B.switch_to st join;
      join_param
  | Va_syntax.Ast.Or, Hir.Ty_optional _ ->
      let lv = lower_expr ops st lhs in
      let is_null =
        B.emit_value st "is_null" Hir.Ty_bool Mir.Prov_unknown (Mir.Is_null lv)
          span
      in
      let rhs_block = B.new_block st "fallback" [] in
      let join_param = B.fresh_value st "or" e.Hir.ety span lv.Mir.vprov in
      let join = B.new_block st "or.join" [ join_param ] in
      let present =
        B.emit_value st "unwrap" e.Hir.ety lv.Mir.vprov (Mir.Unwrap_optional lv)
          span
      in
      B.terminate st
        (Mir.Branch (is_null, rhs_block.B.bid, [], join.B.bid, [ present ]))
        span;
      B.switch_to st rhs_block;
      let rv = lower_expr ops st rhs in
      B.jump_to st join [ coerce st rv e.Hir.ety span ] span;
      B.switch_to st join;
      join_param
  | Va_syntax.Ast.Or, _ ->
      let lv = lower_expr ops st lhs in
      let rhs_block = B.new_block st "or.rhs" [] in
      let join_param =
        B.fresh_value st "or" Hir.Ty_bool span Mir.Prov_unknown
      in
      let join = B.new_block st "or.join" [ join_param ] in
      let true_v =
        B.emit_value st "true" Hir.Ty_bool Mir.Prov_unknown
          (Mir.Const (Hir.Lit_bool, "true"))
          span
      in
      B.terminate st
        (Mir.Branch (lv, join.B.bid, [ true_v ], rhs_block.B.bid, []))
        span;
      B.switch_to st rhs_block;
      let rv = lower_expr ops st rhs in
      B.jump_to st join [ rv ] span;
      B.switch_to st join;
      join_param
  | _ ->
      let lv = lower_expr ops st lhs in
      let rv = lower_expr ops st rhs in
      B.emit_value st "bin" e.Hir.ety Mir.Prov_unknown
        (Mir.Binary (op, lv, rv, checked_binop st op lhs.Hir.ety))
        span

and lower_field ops st e base field =
  let span = e.Hir.espan in
  match base.Hir.ety with
  | Hir.Ty_module path ->
      B.emit_value st field e.Hir.ety Mir.Prov_static
        (Mir.Fn_ref [ path; field ])
        span
  | (Hir.Ty_slice _ | Hir.Ty_array _ | Hir.Ty_str) when field = "len" ->
      let bv = lower_expr ops st base in
      B.emit_value st "len" e.Hir.ety Mir.Prov_unknown (Mir.Slice_len bv) span
  | _ ->
      let bv = lower_expr ops st base in
      let declared_ty =
        match base.Hir.ety with
        | Hir.Ty_record fields -> (
            match List.find_opt (fun (n, _, _) -> n = field) fields with
            | Some (_, ty, _) -> ty
            | None -> e.Hir.ety)
        | Hir.Ty_named path -> (
            match Mir.decl_fields st.B.decls path with
            | Some tys -> (
                let declared =
                  List.find_map
                    (function
                      | Mir.Decl_struct (n, fs, _)
                        when n
                             =
                             match List.rev path with
                             | last :: _ -> last
                             | [] -> "" ->
                          Some fs
                      | Mir.Decl_struct _ | Mir.Decl_enum _ | Mir.Decl_alias _
                        ->
                          None)
                    st.B.decls
                in
                ignore tys;
                match declared with
                | Some fs -> (
                    match
                      List.find_opt
                        (fun (f : Hir.field) -> f.Hir.fname = field)
                        fs
                    with
                    | Some f -> f.Hir.fty
                    | None -> e.Hir.ety)
                | None -> e.Hir.ety)
            | None -> e.Hir.ety)
        | _ -> e.Hir.ety
      in
      B.emit_value st field declared_ty bv.Mir.vprov
        (Mir.Extract (bv, field))
        span

and lower_slice ops st e base lo hi inclusive =
  let span = e.Hir.espan in
  (* Slice of an array place aliases the slot (D-MEM-14 frame slice). *)
  let bv =
    match base.Hir.ety with
    | Hir.Ty_array _ -> (
        match addr_of_expr ops st base with
        | Some addr -> addr
        | None -> lower_expr ops st base)
    | _ -> lower_expr ops st base
  in
  let len =
    match base.Hir.ety with
    | Hir.Ty_array (Some n, _) -> const_int st n (Hir.Ty_int Hir.Usize) span
    | _ ->
        B.emit_value st "len" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
          (Mir.Slice_len bv) span
  in
  let lo_v =
    match lo with
    | Some x -> lower_expr ops st x
    | None -> const_int st 0 (Hir.Ty_int Hir.Usize) span
  in
  let hi_v =
    match hi with
    | Some x ->
        let hv = lower_expr ops st x in
        if inclusive then
          B.emit_value st "hi" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
            (Mir.Binary
               ( Va_syntax.Ast.Add,
                 hv,
                 const_int st 1 (Hir.Ty_int Hir.Usize) span,
                 true ))
            span
        else hv
    | None -> len
  in
  (* Slice end is exclusive: hi <= len and lo <= hi, expressed through
     the strict Bounds_check against len+1 / hi+1. *)
  let len_plus =
    B.emit_value st "len.plus" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
      (Mir.Binary
         ( Va_syntax.Ast.Add,
           len,
           const_int st 1 (Hir.Ty_int Hir.Usize) span,
           false ))
      span
  in
  B.emit st (Mir.Bounds_check (hi_v, len_plus)) span;
  let hi_plus =
    B.emit_value st "hi.plus" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
      (Mir.Binary
         ( Va_syntax.Ast.Add,
           hi_v,
           const_int st 1 (Hir.Ty_int Hir.Usize) span,
           false ))
      span
  in
  B.emit st (Mir.Bounds_check (lo_v, hi_plus)) span;
  let slice_len =
    B.emit_value st "slice.len" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
      (Mir.Binary (Va_syntax.Ast.Sub, hi_v, lo_v, false))
      span
  in
  let prov =
    match base.Hir.edesc with
    | Hir.Expr_name [ name ] -> (
        match (B.lookup st name, base.Hir.ety) with
        | Some slot, Hir.Ty_array _ -> Mir.Prov_frame (name, slot.Mir.sdepth)
        | _ -> bv.Mir.vprov)
    | _ -> bv.Mir.vprov
  in
  B.emit_value st "slice" e.Hir.ety prov
    (Mir.Make_slice (bv, lo_v, slice_len))
    span

and lower_propagate ops st e inner =
  let span = e.Hir.espan in
  let v = lower_expr ops st inner in
  let is_err =
    B.emit_value st "is_error" Hir.Ty_bool Mir.Prov_unknown (Mir.Is_error v)
      span
  in
  let err_block = B.new_block st "propagate.err" [] in
  let ok_block = B.new_block st "propagate.ok" [] in
  B.terminate st
    (Mir.Branch (is_err, err_block.B.bid, [], ok_block.B.bid, []))
    span;
  B.switch_to st err_block;
  let ret_v = coerce st v st.B.ret_ty span in
  B.cleanup_then ops st ~error:true ~entries:(B.defer_snapshot st)
    (Mir.Return (Some ret_v)) span;
  B.switch_to st ok_block;
  B.emit_value st "unwrap" e.Hir.ety v.Mir.vprov (Mir.Unwrap_error v) span

(* Arguments evaluate in written order (D-SYN-9) but bind by name:
   reorder evaluated values into fixed-parameter order, returning
   overflow (rest/variadic) values separately in written order. *)
and reorder_args params args values =
  if not (List.exists (fun a -> a.Hir.aname <> None) args) then (values, [])
  else
    let fixed = List.filter (fun (_, _, rest) -> not rest) params in
    let slots = Array.make (List.length fixed) None in
    let extras = ref [] in
    let next_free () =
      let rec go i =
        if i >= Array.length slots then None
        else if slots.(i) = None then Some i
        else go (i + 1)
      in
      go 0
    in
    List.iter2
      (fun a v ->
        let idx =
          match a.Hir.aname with
          | Some name ->
              let rec find i = function
                | [] -> None
                | (pname, _, _) :: rest ->
                    if pname = Some name then Some i else find (i + 1) rest
              in
              find 0 fixed
          | None -> next_free ()
        in
        match idx with
        | Some i when slots.(i) = None -> slots.(i) <- Some v
        | _ -> extras := v :: !extras)
      args values;
    let ordered =
      Array.fold_right
        (fun slot acc -> match slot with Some v -> v :: acc | None -> acc)
        slots []
    in
    (ordered, List.rev !extras)

(* Coerce evaluated arguments to declared parameter types (error-union
   and optional wrapping, slice coercion) at call boundaries. *)
and coerce_args st span params values =
  let rec go params values =
    match (params, values) with
    | [], _ -> values
    | (_, ty, true) :: _, v :: rest ->
        if v.Mir.vty = ty then v :: go params rest
        else
          let elem = match ty with Hir.Ty_slice (elem, _) -> elem | t -> t in
          coerce st v elem span :: go params rest
    | (_, Hir.Ty_invalid, false) :: prest, v :: rest -> v :: go prest rest
    | (_, ty, false) :: prest, v :: rest -> coerce st v ty span :: go prest rest
    | _ :: _, [] -> []
  in
  go params values

and lower_call ops st e kind callee args =
  let span = e.Hir.espan in
  match kind with
  | Hir.Call_conversion -> (
      let values = List.map (fun a -> lower_expr ops st a.Hir.aexpr) args in
      match values with
      | [ v ] ->
          B.emit_value st "convert" e.Hir.ety v.Mir.vprov
            (Mir.Convert (v, e.Hir.ety))
            span
      | _ -> zero st e.Hir.ety span)
  | Hir.Call_method -> (
      match callee.Hir.edesc with
      | Hir.Expr_field (receiver, method_name) ->
          (* Receiver adjustment (D-FUN-6): auto-ref for *T self,
             auto-deref for value self on a pointer receiver. *)
          let self_ty =
            match callee.Hir.ety with
            | Hir.Ty_fn fn_ty -> (
                match fn_ty.Hir.params with
                | (_, t, _) :: _ -> Some t
                | [] -> None)
            | _ -> None
          in
          let rv =
            match (self_ty, receiver.Hir.ety) with
            | Some (Hir.Ty_pointer _), Hir.Ty_pointer _ ->
                lower_expr ops st receiver
            | Some (Hir.Ty_pointer _), _ -> (
                match addr_of_expr ops st receiver with
                | Some addr -> addr
                | None -> lower_expr ops st receiver)
            | Some t, Hir.Ty_pointer inner when t = inner ->
                let pv = lower_expr ops st receiver in
                B.emit_value st "deref" t pv.Mir.vprov (Mir.Load_ptr pv) span
            | _ -> lower_expr ops st receiver
          in
          (* HIR method args include the receiver first; rv is the
             adjusted receiver, so skip the unadjusted copy. *)
          let rest_args = match args with _ :: rest -> rest | [] -> [] in
          let evaluated =
            List.map (fun a -> lower_expr ops st a.Hir.aexpr) rest_args
          in
          let ordered, extras =
            match callee.Hir.ety with
            | Hir.Ty_fn fn_ty -> (
                match fn_ty.Hir.params with
                | _ :: tail -> reorder_args tail rest_args evaluated
                | [] -> (evaluated, []))
            | _ -> (evaluated, [])
          in
          let values =
            match callee.Hir.ety with
            | Hir.Ty_fn fn_ty ->
                coerce_args st span fn_ty.Hir.params (rv :: (ordered @ extras))
            | _ -> rv :: (ordered @ extras)
          in
          let fn_ref =
            B.emit_value st method_name callee.Hir.ety Mir.Prov_static
              (Mir.Fn_ref [ method_name ]) span
          in
          let prov =
            if Mir.is_backdrop_ty e.Hir.ety then
              Mir.Prov_backdrop_stack st.B.depth
            else Mir.Prov_unknown
          in
          B.emit_value st "call" e.Hir.ety prov
            (Mir.Call (fn_ref, values, Mir.Call_method))
            span
      | _ -> lower_plain_call ops st e kind callee args)
  | Hir.Call_normal | Hir.Call_extern | Hir.Call_fmt ->
      lower_plain_call ops st e kind callee args

and lower_plain_call ops st e kind callee args =
  let span = e.Hir.espan in
  let callee_v = lower_expr ops st callee in
  (* Rest parameters (D-FUN-5): materialize trailing arguments as a
     caller-stack array passed as a slice. *)
  let values =
    match callee.Hir.ety with
    | Hir.Ty_fn fn_ty
      when List.exists (fun (_, _, rest) -> rest) fn_ty.Hir.params
           && not (List.exists (fun a -> a.Hir.aspread) args) ->
        let evaluated =
          List.map (fun a -> lower_expr ops st a.Hir.aexpr) args
        in
        let fixed_values, rest_values =
          if List.exists (fun a -> a.Hir.aname <> None) args then
            reorder_args fn_ty.Hir.params args evaluated
          else
            let fixed =
              List.length
                (List.filter (fun (_, _, rest) -> not rest) fn_ty.Hir.params)
            in
            let rec split n xs =
              if n = 0 then ([], xs)
              else
                match xs with
                | [] -> ([], [])
                | x :: rest ->
                    let a, b = split (n - 1) rest in
                    (x :: a, b)
            in
            split fixed evaluated
        in
        let elem_ty =
          match List.find_opt (fun (_, _, rest) -> rest) fn_ty.Hir.params with
          | Some (_, Hir.Ty_slice (elem, _), _) -> elem
          | Some (_, t, _) -> t
          | None -> Hir.Ty_invalid
        in
        let array_ty = Hir.Ty_array (Some (List.length rest_values), elem_ty) in
        let agg =
          B.emit_value st "rest" array_ty Mir.Prov_unknown
            (Mir.Aggregate (Mir.Agg_array, rest_values))
            span
        in
        let slice = coerce st agg (Hir.Ty_slice (elem_ty, true)) span in
        fixed_values @ [ slice ]
    | Hir.Ty_fn fn_ty ->
        let evaluated =
          List.map (fun a -> lower_expr ops st a.Hir.aexpr) args
        in
        let ordered, extras = reorder_args fn_ty.Hir.params args evaluated in
        ordered @ extras
    | _ -> List.map (fun a -> lower_expr ops st a.Hir.aexpr) args
  in
  let values =
    match callee.Hir.ety with
    | Hir.Ty_fn fn_ty -> coerce_args st span fn_ty.Hir.params values
    | _ -> values
  in
  let call_kind =
    match kind with
    | Hir.Call_extern -> Mir.Call_extern
    | Hir.Call_method -> Mir.Call_method
    | Hir.Call_normal | Hir.Call_conversion | Hir.Call_fmt -> (
        match callee.Hir.edesc with
        | Hir.Expr_name [ name ] when List.mem name st.B.fn_names ->
            Mir.Call_direct
        | Hir.Expr_name _ -> Mir.Call_indirect
        | Hir.Expr_field (base, _) -> (
            match base.Hir.ety with
            | Hir.Ty_module _ -> Mir.Call_direct
            | _ -> Mir.Call_indirect)
        | _ -> Mir.Call_indirect)
  in
  let prov =
    if Mir.is_backdrop_ty e.Hir.ety then
      match callee.Hir.edesc with
      | Hir.Expr_field (base, "root") -> (
          match base.Hir.ety with
          | Hir.Ty_module _ -> Mir.Prov_static
          | _ -> Mir.Prov_backdrop_stack st.B.depth)
      | Hir.Expr_name [ "backdrop"; "root" ] -> Mir.Prov_static
      | _ -> Mir.Prov_backdrop_stack st.B.depth
    else Mir.Prov_unknown
  in
  B.emit_value st "call" e.Hir.ety prov
    (Mir.Call (callee_v, values, call_kind))
    span
