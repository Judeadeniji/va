open Va_base
open Va_hir
module B = Lower_hir_builder

let zero = Lower_hir_coerce.zero
let const_int = Lower_hir_coerce.const_int
let is_error_ty = Lower_hir_coerce.is_error_ty
let coerce = Lower_hir_coerce.coerce
let checked_binop = Lower_hir_coerce.checked_binop
let elem_ty_of = Lower_hir_coerce.elem_ty_of

let rec lower_expr ops st (e : Hir.expr) : Mir.value =
  let v = lower_expr_raw ops st e in
  (* A [never]-typed expression never falls through: [panic(...)], a
     call to a [never] function, [unreachable], or an [if]/[switch]
     whose arms all diverge. Terminate the block so following code
     lowers into a dead block and flow analysis flags it unreachable
     (D-CTL-7). The diverging instruction's unwind edge still runs
     defers on the panic path; the trap only fires if a lying
     [never] callee returns anyway. *)
  (match (e.Hir.ety, e.Hir.edesc) with
  | Hir.Ty_never, Hir.Expr_name _ ->
      (* Reading a [never] binding does not itself diverge; the
         initializer that produced it already terminated the block,
         and terminating again here would fragment one dead region
         into a diagnostic per use. *)
      ()
  | Hir.Ty_never, _ ->
      if not (B.is_terminated st) then
        B.terminate st (Mir.Trap Mir.Trap_panic) e.Hir.espan
  | _ -> ());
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
  | Hir.Expr_call (kind, callee, args) ->
      Lower_hir_call.lower_call ~addr_of_expr ops st e kind callee args
  | Hir.Expr_field (base, field) -> lower_field ops st e base field
  | Hir.Expr_tuple_index (base, index) ->
      let bv = lower_expr ops st base in
      B.emit_value st "elem" e.Hir.ety bv.Mir.vprov
        (Mir.Extract (bv, string_of_int index))
        span
  | Hir.Expr_index (base, index) -> (
      match base.Hir.ety with
      | Hir.Ty_vec (_, n) ->
          let bv = lower_expr ops st base in
          let iv = lower_expr ops st index in
          let len = const_int st n (Hir.Ty_int Hir.Usize) span in
          B.emit st (Mir.Bounds_check (iv, len)) span;
          B.emit_value st "lane" e.Hir.ety Mir.Prov_unknown
            (Mir.Intrinsic ("vec_extract", None, None, [ bv; iv ]))
            span
      | _ ->
          let addr = index_addr ops st base index span in
          B.emit_value st "load" e.Hir.ety (prov_of_base ops st base)
            (Mir.Load_ptr addr) span)
  | Hir.Expr_slice (base, lo, hi, inclusive) ->
      lower_slice ops st e base lo hi inclusive
  | Hir.Expr_propagate inner -> lower_propagate ops st e inner
  | Hir.Expr_unwrap_optional inner -> (
      let v = lower_expr ops st inner in
      (* Flow narrowing may already have extracted the payload: after
         [if r == null { return }], [r] reads as the inner type and
         lowering it unwraps the optional slot, so [r.?] is the
         identity. Typeck marks that case by giving the operand the
         result type itself; a real unwrap has operand [?result].
         Comparing types (not just checking the lowered value is
         optional) keeps a narrowed [??T] from unwrapping the inner
         [?T] a second time. *)
      if inner.Hir.ety = e.Hir.ety then v
      else
        match v.Mir.vty with
        | Hir.Ty_optional _ ->
            B.emit_value st "unwrap" e.Hir.ety v.Mir.vprov
              (Mir.Unwrap_optional v) span
        | _ -> v)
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
                      | Mir.Decl_struct (n, fs, _, _)
                        when n = Mir.decl_key named ->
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
      (* A capturing closure's environment lives in this frame, so the
         closure value itself cannot escape the call. *)
      let prov =
        match captures with
        | [] -> Mir.Prov_static
        | _ -> Mir.Prov_frame ("closure", st.B.depth)
      in
      B.emit_value st "closure" e.Hir.ety prov
        (Mir.Closure (name, capture_values))
        span
  | Hir.Expr_intrinsic
      (("is_zero_valid" | "is_any_bits_valid"), _ty_arg, field, _args) ->
      (* Decided during typechecking; lowering is a bool constant. *)
      B.emit_value st "intrinsic.validity" Hir.Ty_bool Mir.Prov_static
        (Mir.Const (Hir.Lit_bool, Option.value field ~default:"false"))
        span
  | Hir.Expr_intrinsic (name, ty_arg, field, args) ->
      let values = List.map (lower_expr ops st) args in
      let values =
        match (name, ty_arg) with
        | "variant_of", Some (Hir.Ty_named path) ->
            (* Variant names ride along as string constants, plus a
               fallback for a tag no variant has (only reachable
               through unsafe bit tricks). Codegen selects by tag. *)
            let variants =
              match Hir.builtin_variant_names path with
              | Some names -> names
              | None -> (
                  match
                    List.find_map
                      (function
                        | Mir.Decl_enum (n, _, _, variants)
                          when n = Mir.decl_key path ->
                            Some
                              (List.map
                                 (fun (v : Hir.variant) -> v.Hir.vname)
                                 variants)
                        | Mir.Decl_struct _ | Mir.Decl_enum _ | Mir.Decl_alias _
                          ->
                            None)
                      st.B.decls
                  with
                  | Some names -> names
                  | None -> [])
            in
            values
            @ List.map
                (fun variant ->
                  B.emit_value st "variant_of.name" Hir.Ty_str Mir.Prov_static
                    (Mir.Const (Hir.Lit_string, "\"" ^ variant ^ "\""))
                    span)
                (variants @ [ "<unknown>" ])
        | _ -> values
      in
      let prov =
        (* Only @ptr_cast and @const_cast preserve provenance;
           loads/casts produce fresh values that do not alias the
           frame slot. Variant names are static strings. *)
        match (name, values) with
        | ("ptr_cast" | "const_cast"), v :: _ -> v.Mir.vprov
        | "variant_of", _ -> Mir.Prov_static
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
      let values = List.rev values in
      let result =
        B.emit_value st "asm" e.Hir.ety Mir.Prov_unknown
          (Mir.Asm (template, values, List.rev clobbers))
          span
      in
      (* Outputs write back into their variables (tied read-write
         operands); the asm value itself is the single output or a
         tuple of outputs, for expression position. *)
      let outputs =
        List.filter_map
          (fun (oe, role) ->
            if role = "outputs" then
              match oe.Hir.edesc with
              | Hir.Expr_name [ name ] -> Some (name, oe.Hir.ety)
              | _ -> None
            else None)
          operands
      in
      List.iteri
        (fun i (name, ty) ->
          match B.lookup st name with
          | None -> ()
          | Some slot ->
              let value =
                if List.length outputs = 1 then result
                else
                  B.emit_value st "asm.out" ty Mir.Prov_unknown
                    (Mir.Extract (result, string_of_int i))
                    span
              in
              B.emit st (Mir.Store (slot, value)) span)
        outputs;
      result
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
      | Some slot ->
          let loaded =
            B.emit_value st name slot.Mir.sty Mir.Prov_unknown (Mir.Load slot)
              span
          in
          (* Narrowing (D-ERR-3): HIR retypes the name in each branch;
             extract the payload/tag from the union slot here. *)
          if slot.Mir.sty = e.Hir.ety then loaded
          else
            (* Chained checks peel more than one layer: [?i32 | E]
               narrowed to [i32] unwraps error, then optional. *)
            let rec reachable ty =
              ty = e.Hir.ety
              ||
              match ty with
              | Hir.Ty_error_union (payload, _) -> reachable payload
              | Hir.Ty_optional inner -> reachable inner
              | _ -> false
            in
            let rec peel v =
              if v.Mir.vty = e.Hir.ety then v
              else
                match v.Mir.vty with
                | Hir.Ty_error_union (payload, _) when reachable payload ->
                    peel
                      (B.emit_value st name payload Mir.Prov_unknown
                         (Mir.Unwrap_error v) span)
                | Hir.Ty_optional inner when reachable inner ->
                    peel
                      (B.emit_value st name inner Mir.Prov_unknown
                         (Mir.Unwrap_optional v) span)
                | _ ->
                    B.emit_value st name e.Hir.ety Mir.Prov_unknown
                      (Mir.Convert (v, e.Hir.ety))
                      span
            in
            peel loaded
      | None ->
          if
            match e.Hir.ety with
            | Hir.Ty_module _ | Hir.Ty_type -> true
            | _ -> false
          then zero st e.Hir.ety span
          else if List.mem name st.B.fn_names then
            B.emit_value st name e.Hir.ety Mir.Prov_static (Mir.Fn_value path)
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
  | [ "builtin"; member ] -> (
      (* Runtime reads of [builtin] facts materialize as constants:
         enum facts as their variant tag, [ptr_bits] as an integer,
         and the string facts as string literals. *)
      let target = st.B.target in
      let variant name =
        B.emit_value st ("builtin." ^ member) e.Hir.ety Mir.Prov_static
          (Mir.Aggregate (Mir.Agg_variant [ name ], []))
          span
      in
      let text value =
        B.emit_value st ("builtin." ^ member) Hir.Ty_str Mir.Prov_static
          (Mir.Const (Hir.Lit_string, "\"" ^ String.escaped value ^ "\""))
          span
      in
      match member with
      | "os" -> variant (Target.os_to_string target.Target.os)
      | "arch" -> variant (Target.arch_to_string target.Target.arch)
      | "abi" -> variant (Target.abi_to_string target.Target.abi)
      | "endian" -> variant (Target.endian_to_string target.Target.endian)
      | "optimize" -> variant (Target.optimize_to_string target.Target.optimize)
      | "ptr_bits" ->
          B.emit_value st "builtin.ptr_bits" (Hir.Ty_int Hir.U8) Mir.Prov_static
            (Mir.Const (Hir.Lit_int, string_of_int target.Target.ptr_bits))
            span
      | "simd_bits" ->
          B.emit_value st "builtin.simd_bits" (Hir.Ty_int Hir.U16)
            Mir.Prov_static
            (Mir.Const (Hir.Lit_int, string_of_int (Target.simd_bits target)))
            span
      | "compiler_version" -> text Target.compiler_version
      | "target_name" -> text (Target.target_name target)
      | _ -> zero st e.Hir.ety span)
  | [ "builtin"; (("compiler_version" | "target_name") as member); "len" ] ->
      let value =
        if member = "compiler_version" then Target.compiler_version
        else Target.target_name st.B.target
      in
      B.emit_value st "builtin.len" (Hir.Ty_int Hir.Usize) Mir.Prov_static
        (Mir.Const (Hir.Lit_int, string_of_int (String.length value)))
        span
  | [ "builtin"; _type_name; variant ] ->
      B.emit_value st "variant" e.Hir.ety Mir.Prov_static
        (Mir.Aggregate (Mir.Agg_variant [ variant ], []))
        span
  | _ -> (
      match e.Hir.ety with
      | Hir.Ty_fn _ ->
          B.emit_value st "fn" e.Hir.ety Mir.Prov_static (Mir.Fn_value path)
            span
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
      match base.Hir.ety with
      | Hir.Ty_module path ->
          Some
            (B.emit_value st ("addr." ^ field) (Hir.Ty_pointer e.Hir.ety)
               Mir.Prov_static
               (Mir.Global_ref [ path; field ])
               span)
      | _ -> (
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
          | None -> None))
  | Hir.Expr_index (base, index) -> Some (index_addr ops st base index span)
  | Hir.Expr_unary (Va_syntax.Ast.Deref, operand) ->
      Some (lower_expr ops st operand)
  | _ -> None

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
      (* Integer negation is 0 - x, checked like plain subtraction
         in every build mode: negating the minimum panics. *)
      let int_neg =
        match (op, e.Hir.ety) with
        | Va_syntax.Ast.Neg, Hir.Ty_int _ -> true
        | _ -> false
      in
      if int_neg then
        B.emit_value st "neg" e.Hir.ety Mir.Prov_unknown
          (Mir.Binary
             ( Va_syntax.Ast.Sub,
               const_int st 0 e.Hir.ety span,
               v,
               checked_binop Va_syntax.Ast.Sub e.Hir.ety ))
          span
      else
        B.emit_value st "unary" e.Hir.ety Mir.Prov_unknown
          (Mir.Unary (op, v))
          span

and lower_binary ops st e op lhs rhs =
  let span = e.Hir.espan in
  match (op, lhs.Hir.ety) with
  | Va_syntax.Ast.Is_type, _ ->
      let lv = lower_expr ops st lhs in
      Lower_hir_coerce.union_member_test st lv rhs.Hir.ety span
  | Va_syntax.Ast.And, Hir.Ty_bool ->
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
        (Mir.Branch (lv, rhs_block.B.bid, [], join.B.bid, [ false_v ], false))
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
        (Mir.Branch
           (is_null, rhs_block.B.bid, [], join.B.bid, [ present ], false))
        span;
      B.switch_to st rhs_block;
      let rv = lower_expr ops st rhs in
      B.jump_to st join [ coerce st rv e.Hir.ety span ] span;
      B.switch_to st join;
      join_param
  | Va_syntax.Ast.Or, Hir.Ty_bool ->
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
        (Mir.Branch (lv, join.B.bid, [ true_v ], rhs_block.B.bid, [], false))
        span;
      B.switch_to st rhs_block;
      let rv = lower_expr ops st rhs in
      B.jump_to st join [ rv ] span;
      B.switch_to st join;
      join_param
  | (Va_syntax.Ast.Eq | Va_syntax.Ast.Not_eq), (Hir.Ty_optional _ | Hir.Ty_null)
    when lhs.Hir.ety = Hir.Ty_null || rhs.Hir.ety = Hir.Ty_null
         || lhs.Hir.edesc = Hir.Expr_null
         || rhs.Hir.edesc = Hir.Expr_null ->
      let lv = lower_expr ops st lhs in
      let rv = lower_expr ops st rhs in
      let v = if lhs.Hir.ety = Hir.Ty_null then rv else lv in
      let is_null =
        B.emit_value st "is_null" Hir.Ty_bool Mir.Prov_unknown (Mir.Is_null v)
          span
      in
      if op = Va_syntax.Ast.Eq then is_null
      else
        B.emit_value st "not_null" Hir.Ty_bool Mir.Prov_unknown
          (Mir.Unary (Va_syntax.Ast.Not, is_null))
          span
  | _ ->
      let lv = lower_expr ops st lhs in
      let rv = lower_expr ops st rhs in
      (* Equality operands meet at a common type: [?i32 | E]
         compared with a plain [i32], or [str | E] with an error
         variant, coerces the narrower side first. Without this
         codegen reads one operand with the other's layout. *)
      let lv, rv =
        match op with
        | Va_syntax.Ast.Eq | Va_syntax.Ast.Not_eq ->
            if lv.Mir.vty = rv.Mir.vty then (lv, rv)
            else if Lower_hir_coerce.coerces_to st rv.Mir.vty lv.Mir.vty then
              (lv, coerce st rv lv.Mir.vty span)
            else if Lower_hir_coerce.coerces_to st lv.Mir.vty rv.Mir.vty then
              (coerce st lv rv.Mir.vty span, rv)
            else (lv, rv)
        | _ -> (lv, rv)
      in
      B.emit_value st "bin" e.Hir.ety Mir.Prov_unknown
        (Mir.Binary (op, lv, rv, checked_binop op lhs.Hir.ety))
        span

and lower_field ops st e base field =
  let span = e.Hir.espan in
  match base.Hir.ety with
  | Hir.Ty_module "builtin" -> lower_name ops st e [ "builtin"; field ]
  | Hir.Ty_module path -> (
      match e.Hir.ety with
      | Hir.Ty_fn _ ->
          B.emit_value st field e.Hir.ety Mir.Prov_static
            (Mir.Fn_value [ path; field ])
            span
      | _ ->
          let gv =
            B.emit_value st field (Hir.Ty_pointer e.Hir.ety) Mir.Prov_static
              (Mir.Global_ref [ path; field ])
              span
          in
          B.emit_value st field e.Hir.ety Mir.Prov_unknown (Mir.Load_ptr gv)
            span)
  | Hir.Ty_array (Some n, _) when field = "len" ->
      (* A fixed array is not a fat pointer; its length is the static
         size. Still lower the base for its effects. *)
      ignore (lower_expr ops st base);
      const_int st n e.Hir.ety span
  | (Hir.Ty_slice _ | Hir.Ty_str) when field = "len" ->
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
                      | Mir.Decl_struct (n, fs, _, _) when n = Mir.decl_key path
                        ->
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
  (match base.Hir.ety with
  | Hir.Ty_str ->
      B.emit st (Mir.Utf8_boundary_check (bv, lo_v, len)) span;
      B.emit st (Mir.Utf8_boundary_check (bv, hi_v, len)) span
  | _ -> ());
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
  let v = lower_expr ops st inner in
  (* As with [.?]: flow narrowing may already have extracted the
     success payload, making [v?] the identity, which typeck marks
     by giving the operand the result type itself. Only an
     error-union operand gets the error test and unwrap. *)
  if inner.Hir.ety = e.Hir.ety then v
  else
    match v.Mir.vty with
    | Hir.Ty_error_union _ -> lower_propagate_union ops st e v
    | _ -> v

and lower_propagate_union ops st e v =
  let span = e.Hir.espan in
  let is_err =
    B.emit_value st "is_error" Hir.Ty_bool Mir.Prov_unknown (Mir.Is_error v)
      span
  in
  let err_block = B.new_block st "propagate.err" [] in
  let ok_block = B.new_block st "propagate.ok" [] in
  B.terminate st
    (Mir.Branch (is_err, err_block.B.bid, [], ok_block.B.bid, [], false))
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
