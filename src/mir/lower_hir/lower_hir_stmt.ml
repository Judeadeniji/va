open Va_base
open Va_hir
module B = Lower_hir_builder
module E = Lower_hir_expr

let zero st ty span =
  B.emit_value st "zero" ty Mir.Prov_unknown (Mir.Zero ty) span

let rec bind_pattern ops st (pat : Hir.pattern) value =
  let span = pat.Hir.pspan in
  match pat.Hir.pdesc with
  | Hir.Pat_name name ->
      let slot = B.new_slot st name pat.Hir.pty span in
      B.bind st name slot;
      B.emit st (Mir.Store (slot, E.coerce st value pat.Hir.pty span)) span
  | Hir.Pat_wildcard -> ()
  | Hir.Pat_tuple pats ->
      List.iteri
        (fun i (sub : Hir.pattern) ->
          let elem =
            B.emit_value st "elem" sub.Hir.pty value.Mir.vprov
              (Mir.Extract (value, string_of_int i))
              sub.Hir.pspan
          in
          bind_pattern ops st sub elem)
        pats
  | Hir.Pat_record (_, fields) ->
      List.iter
        (fun (field, (sub : Hir.pattern)) ->
          let elem =
            B.emit_value st field sub.Hir.pty value.Mir.vprov
              (Mir.Extract (value, field))
              sub.Hir.pspan
          in
          bind_pattern ops st sub elem)
        fields
  | Hir.Pat_literal _ | Hir.Pat_range _ | Hir.Pat_path _ | Hir.Pat_type _
  | Hir.Pat_invalid ->
      ()

(* Bare pattern assignment stores into existing slots/globals; it never
   creates a binding. *)
let rec assign_pattern ops st (pat : Hir.pattern) value =
  let span = pat.Hir.pspan in
  match pat.Hir.pdesc with
  | Hir.Pat_name name -> (
      match B.lookup st name with
      | Some slot ->
          B.emit st (Mir.Store (slot, E.coerce st value slot.Mir.sty span)) span
      | None ->
          if List.mem name st.B.global_names then
            let addr =
              B.emit_value st name (Hir.Ty_pointer pat.Hir.pty) Mir.Prov_static
                (Mir.Global_ref [ name ]) span
            in
            B.emit st
              (Mir.Store_ptr (addr, E.coerce st value pat.Hir.pty span))
              span)
  | Hir.Pat_wildcard -> ()
  | Hir.Pat_tuple pats ->
      List.iteri
        (fun i (sub : Hir.pattern) ->
          let elem =
            B.emit_value st "elem" sub.Hir.pty value.Mir.vprov
              (Mir.Extract (value, string_of_int i))
              sub.Hir.pspan
          in
          assign_pattern ops st sub elem)
        pats
  | Hir.Pat_record (_, fields) ->
      List.iter
        (fun (field, (sub : Hir.pattern)) ->
          let elem =
            B.emit_value st field sub.Hir.pty value.Mir.vprov
              (Mir.Extract (value, field))
              sub.Hir.pspan
          in
          assign_pattern ops st sub elem)
        fields
  | Hir.Pat_literal _ | Hir.Pat_range _ | Hir.Pat_path _ | Hir.Pat_type _
  | Hir.Pat_invalid ->
      ()

let defers_above st count =
  let entries = B.defer_snapshot st in
  let total = List.length entries in
  List.filteri (fun i _ -> i < total - count) entries

let rec lower_block ops st (block : Hir.block) : Mir.value =
  B.push_scope st;
  let defer_count_at_entry = List.length (B.defer_snapshot st) in
  let stmts = block.Hir.bstmts in
  let rec go = function
    | [] -> zero st block.Hir.bty block.Hir.bspan
    | [ last ] -> (
        match last.Hir.sdesc with
        | Hir.Stmt_expr expr ->
            let v = ops.B.expr st expr in
            let entries = defers_above st defer_count_at_entry in
            st.B.defers <-
              List.filteri
                (fun i _ -> i >= List.length entries)
                (B.defer_snapshot st);
            if entries = [] then E.coerce st v block.Hir.bty last.Hir.sspan
            else
              let join_param =
                B.fresh_value st "block" block.Hir.bty block.Hir.bspan
                  v.Mir.vprov
              in
              let join = B.new_block st "block.exit" [ join_param ] in
              (if not (B.is_terminated st) then
                 let coerced = E.coerce st v block.Hir.bty last.Hir.sspan in
                 match block.Hir.bty with
                 | Hir.Ty_error_union _
                   when B.static_error_form st coerced = Some true ->
                     B.cleanup_then ops st ~error:true ~entries
                       (Mir.Jump (join.B.bid, [ coerced ]))
                       last.Hir.sspan
                 | Hir.Ty_error_union _
                   when B.static_error_form st coerced = Some false ->
                     B.cleanup_then ops st ~error:false ~entries
                       (Mir.Jump (join.B.bid, [ coerced ]))
                       last.Hir.sspan
                 | Hir.Ty_error_union _ ->
                     (* errdefer runs when the block value is an error,
                       including final-expression exits of a value block.
                       A function body block yields void: its last
                       expression is a discarded statement, not a return,
                       so it does not trigger errdefer here; explicit
                       `return` handles that. *)
                     let check_v = coerced in
                     let is_err =
                       B.emit_value st "is_error" Hir.Ty_bool Mir.Prov_unknown
                         (Mir.Is_error check_v) last.Hir.sspan
                     in
                     let err_b = B.new_block st "block.err" [] in
                     let ok_b = B.new_block st "block.ok" [] in
                     B.terminate st
                       (Mir.Branch
                          (is_err, err_b.B.bid, [], ok_b.B.bid, [], false))
                       last.Hir.sspan;
                     B.switch_to st err_b;
                     B.cleanup_then ops st ~error:true ~entries
                       (Mir.Jump (join.B.bid, [ coerced ]))
                       last.Hir.sspan;
                     B.switch_to st ok_b;
                     B.cleanup_then ops st ~error:false ~entries
                       (Mir.Jump (join.B.bid, [ coerced ]))
                       last.Hir.sspan
                 | _ ->
                     B.cleanup_then ops st ~error:false ~entries
                       (Mir.Jump (join.B.bid, [ coerced ]))
                       last.Hir.sspan);
              B.switch_to st join;
              join_param
        | _ ->
            lower_stmt ops st last;
            finish_block ops st block defer_count_at_entry)
    | stmt :: rest ->
        lower_stmt ops st stmt;
        go rest
  in
  let result = go stmts in
  B.pop_scope st;
  result

and finish_block ops st block defer_count_at_entry =
  let entries = defers_above st defer_count_at_entry in
  st.B.defers <-
    List.filteri (fun i _ -> i >= List.length entries) (B.defer_snapshot st);
  if entries <> [] && not (B.is_terminated st) then (
    let join = B.new_block st "block.exit" [] in
    B.cleanup_then ops st ~error:false ~entries
      (Mir.Jump (join.B.bid, []))
      block.Hir.bspan;
    B.switch_to st join);
  if B.is_terminated st then
    (* Do not emit into a fresh dead block after `return`: the value is
       never used, and the dead block drew unreachable-code warnings. *)
    B.fresh_value st "block" block.Hir.bty block.Hir.bspan Mir.Prov_unknown
  else zero st block.Hir.bty block.Hir.bspan

and lower_stmt ops st (stmt : Hir.stmt) =
  B.ensure_open st stmt.Hir.sspan;
  match stmt.Hir.sdesc with
  | Hir.Stmt_decl item -> lower_decl ops st item
  | Hir.Stmt_expr expr -> ignore (ops.B.expr st expr)
  | Hir.Stmt_assign (target, op, rhs) -> lower_assign ops st stmt target op rhs
  | Hir.Stmt_return expr -> lower_return ops st stmt expr
  | Hir.Stmt_break (label, value) -> lower_break ops st stmt label value
  | Hir.Stmt_continue label -> lower_continue ops st stmt label
  | Hir.Stmt_defer expr -> B.register_defer st expr false
  | Hir.Stmt_errdefer expr -> B.register_defer st expr true
  | Hir.Stmt_for (label, pat, iterable, body) ->
      lower_for ops st stmt label pat iterable body
  | Hir.Stmt_invalid -> ()

and lower_decl ops st (item : Hir.item) =
  match item.Hir.idesc with
  | Hir.Item_binding { bpattern; bty; binit; _ } ->
      let value =
        match binit with
        | Some init -> ops.B.expr st init
        | None -> zero st bty item.Hir.ispan
      in
      bind_pattern ops st bpattern value
  | Hir.Item_fn { fname; fparams; fret; fbody; fextern; fvariadic; _ } ->
      let lifted =
        Lower_hir_module.lower_function ~bind_pattern ~lower_block
          ~target:st.B.target ~decls:st.B.decls ~fn_names:st.B.fn_names
          ~global_names:st.B.global_names ~name:fname ~params:fparams ~ret:fret
          ~body:fbody ~span:item.Hir.ispan ~test:false ~extern_:fextern
          ~variadic:fvariadic ()
      in
      st.B.lifted_rev <- List.rev_append lifted st.B.lifted_rev;
      let slot =
        B.new_slot st fname
          (Hir.Ty_fn
             {
               Hir.params =
                 List.map
                   (fun (p : Hir.param) ->
                     (p.Hir.pname, p.Hir.pty, p.Hir.prest))
                   fparams;
               ret = fret;
               variadic = false;
               comptime_params = [];
             })
          item.Hir.ispan
      in
      B.bind st fname slot;
      let fn_ref =
        B.emit_value st fname slot.Mir.sty Mir.Prov_static
          (Mir.Fn_value [ fname ]) item.Hir.ispan
      in
      B.emit st (Mir.Store (slot, fn_ref)) item.Hir.ispan
  | Hir.Item_struct _ | Hir.Item_enum _ | Hir.Item_type_alias _
  | Hir.Item_test _ | Hir.Item_pruned | Hir.Item_invalid ->
      ()

and lower_assign ops st stmt target op rhs =
  let span = stmt.Hir.sspan in
  let compound current =
    match op with
    | Va_syntax.Ast.Assign -> ops.B.expr st rhs
    | _ ->
        let rv = ops.B.expr st rhs in
        let binop =
          match op with
          | Va_syntax.Ast.Assign_add -> Va_syntax.Ast.Add
          | Va_syntax.Ast.Assign_sub -> Va_syntax.Ast.Sub
          | Va_syntax.Ast.Assign_mul -> Va_syntax.Ast.Mul
          | Va_syntax.Ast.Assign_div -> Va_syntax.Ast.Div
          | Va_syntax.Ast.Assign_rem -> Va_syntax.Ast.Rem
          | Va_syntax.Ast.Assign_bit_and -> Va_syntax.Ast.Bit_and
          | Va_syntax.Ast.Assign_bit_or -> Va_syntax.Ast.Bit_or
          | Va_syntax.Ast.Assign_bit_xor -> Va_syntax.Ast.Bit_xor
          | Va_syntax.Ast.Assign_shl -> Va_syntax.Ast.Shl
          | Va_syntax.Ast.Assign_shr -> Va_syntax.Ast.Shr
          | Va_syntax.Ast.Assign_add_sat -> Va_syntax.Ast.Add_sat
          | Va_syntax.Ast.Assign_sub_sat -> Va_syntax.Ast.Sub_sat
          | Va_syntax.Ast.Assign_mul_sat -> Va_syntax.Ast.Mul_sat
          | Va_syntax.Ast.Assign -> Va_syntax.Ast.Add
        in
        B.emit_value st "compound" current.Mir.vty Mir.Prov_unknown
          (Mir.Binary
             ( binop,
               current,
               rv,
               Lower_hir_coerce.checked_binop binop current.Mir.vty ))
          span
  in
  match target with
  | Hir.Target_pattern pat ->
      let value = ops.B.expr st rhs in
      assign_pattern ops st pat value
  | Hir.Target_expr expr -> (
      match expr.Hir.edesc with
      | Hir.Expr_name [ name ] -> (
          match B.lookup st name with
          | Some slot ->
              let current =
                match op with
                | Va_syntax.Ast.Assign -> zero st slot.Mir.sty span
                | _ ->
                    B.emit_value st name slot.Mir.sty Mir.Prov_unknown
                      (Mir.Load slot) span
              in
              let value = compound current in
              B.emit st
                (Mir.Store (slot, E.coerce st value slot.Mir.sty span))
                span
          | None ->
              if List.mem name st.B.global_names then
                let addr =
                  B.emit_value st name (Hir.Ty_pointer expr.Hir.ety)
                    Mir.Prov_static (Mir.Global_ref [ name ]) span
                in
                let current =
                  match op with
                  | Va_syntax.Ast.Assign -> zero st expr.Hir.ety span
                  | _ ->
                      B.emit_value st "load" expr.Hir.ety Mir.Prov_unknown
                        (Mir.Load_ptr addr) span
                in
                let value = compound current in
                B.emit st
                  (Mir.Store_ptr (addr, E.coerce st value expr.Hir.ety span))
                  span
              else ignore (ops.B.expr st rhs))
      | Hir.Expr_index (base, index)
        when match base.Hir.ety with Hir.Ty_vec _ -> true | _ -> false -> (
          match E.addr_of_expr ops st base with
          | Some addr ->
              let vec_v =
                B.emit_value st "vec" base.Hir.ety Mir.Prov_unknown
                  (Mir.Load_ptr addr) span
              in
              let iv = ops.B.expr st index in
              let n =
                match base.Hir.ety with Hir.Ty_vec (_, n) -> n | _ -> 0
              in
              let len =
                B.emit_value st "len" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
                  (Mir.Const (Hir.Lit_int, string_of_int n))
                  span
              in
              B.emit st (Mir.Bounds_check (iv, len)) span;
              let current =
                B.emit_value st "lane" expr.Hir.ety Mir.Prov_unknown
                  (Mir.Intrinsic ("vec_extract", None, None, [ vec_v; iv ]))
                  span
              in
              let value = compound current in
              let updated =
                B.emit_value st "vec" base.Hir.ety Mir.Prov_unknown
                  (Mir.Intrinsic ("vec_insert", None, None, [ vec_v; iv; value ]))
                  span
              in
              B.emit st (Mir.Store_ptr (addr, updated)) span
          | None -> ignore (ops.B.expr st rhs))
      | _ -> (
          match E.addr_of_expr ops st expr with
          | Some addr ->
              let current =
                match op with
                | Va_syntax.Ast.Assign -> zero st expr.Hir.ety span
                | _ ->
                    B.emit_value st "load" expr.Hir.ety Mir.Prov_unknown
                      (Mir.Load_ptr addr) span
              in
              let value = compound current in
              B.emit st
                (Mir.Store_ptr (addr, E.coerce st value expr.Hir.ety span))
                span
          | None -> ignore (ops.B.expr st rhs)))

and lower_return ops st stmt expr =
  let span = stmt.Hir.sspan in
  let value =
    match expr with
    | Some e ->
        let v = ops.B.expr st e in
        Some (E.coerce st v st.B.ret_ty span)
    | None -> (
        (* Bare `return` in a `void | E` function returns the void
           success value; in a plain `void` function there is no value. *)
        match st.B.ret_ty with
        | Hir.Ty_void | Hir.Ty_never -> None
        | ret -> Some (E.coerce st (zero st Hir.Ty_void span) ret span))
  in
  let entries = B.defer_snapshot st in
  match (value, st.B.ret_ty) with
  | Some v, Hir.Ty_error_union _ when B.static_error_form st v = Some true ->
      B.cleanup_then ops st ~error:true ~entries (Mir.Return (Some v)) span
  | Some v, Hir.Ty_error_union _ when B.static_error_form st v = Some false ->
      B.cleanup_then ops st ~error:false ~entries (Mir.Return (Some v)) span
  | Some v, Hir.Ty_error_union _ ->
      let is_err =
        B.emit_value st "is_error" Hir.Ty_bool Mir.Prov_unknown (Mir.Is_error v)
          span
      in
      let err_block = B.new_block st "return.err" [] in
      let ok_block = B.new_block st "return.ok" [] in
      B.terminate st
        (Mir.Branch (is_err, err_block.B.bid, [], ok_block.B.bid, [], false))
        span;
      B.switch_to st err_block;
      B.cleanup_then ops st ~error:true ~entries (Mir.Return (Some v)) span;
      B.switch_to st ok_block;
      B.cleanup_then ops st ~error:false ~entries (Mir.Return (Some v)) span
  | _ -> B.cleanup_then ops st ~error:false ~entries (Mir.Return value) span

and find_loop st label =
  List.find_opt
    (fun (l : B.loop_ctx) ->
      match (label, l.B.llabel) with
      | None, _ -> true
      | Some wanted, Some actual -> wanted = actual
      | Some _, None -> false)
    st.B.loops

and lower_break ops st stmt label value =
  let span = stmt.Hir.sspan in
  match find_loop st label with
  | None -> ()
  | Some loop ->
      let v =
        match value with Some e -> Some (ops.B.expr st e) | None -> None
      in
      let entries = defers_above st loop.B.ldefer_count in
      let args =
        match loop.B.lbreak_ty with
        | Hir.Ty_void | Hir.Ty_never -> []
        | ty -> (
            match v with
            | Some value -> [ E.coerce st value ty span ]
            | None -> [ zero st ty span ])
      in
      B.cleanup_then ops st ~error:false ~entries
        (Mir.Jump (loop.B.lbreak, args))
        span

and lower_continue ops st stmt label =
  let span = stmt.Hir.sspan in
  match find_loop st label with
  | None -> ()
  | Some loop ->
      let entries = defers_above st loop.B.ldefer_count in
      B.cleanup_then ops st ~error:false ~entries
        (Mir.Jump (loop.B.lcontinue, []))
        span

and lower_for ops st stmt label pat iterable body =
  let span = stmt.Hir.sspan in
  let iterable_v =
    match iterable.Hir.ety with
    | Hir.Ty_array (Some n, elem) -> (
        match E.addr_of_expr ops st iterable with
        | Some addr ->
            let zero_v = zero st (Hir.Ty_int Hir.Usize) span in
            let len_v =
              B.emit_value st "for.len" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
                (Mir.Const (Hir.Lit_int, string_of_int n))
                span
            in
            B.emit_value st "for.slice"
              (Hir.Ty_slice (elem, false))
              addr.Mir.vprov
              (Mir.Make_slice (addr, zero_v, len_v))
              span
        | None -> ops.B.expr st iterable)
    | _ -> ops.B.expr st iterable
  in
  let elem_ty = pat.Hir.pty in
  let index_slot = B.new_slot st "for.index" (Hir.Ty_int Hir.Usize) span in
  let start =
    match iterable.Hir.edesc with
    | Hir.Expr_range (Some lo, _, _) ->
        E.coerce st (ops.B.expr st lo) (Hir.Ty_int Hir.Usize) span
    | _ -> zero st (Hir.Ty_int Hir.Usize) span
  in
  B.emit st (Mir.Store (index_slot, start)) span;
  let header = B.new_block st "for.header" [] in
  let body_b = B.new_block st "for.body" [] in
  let step_b = B.new_block st "for.step" [] in
  let exit_b = B.new_block st "for.exit" [] in
  B.jump_to st header [] span;
  B.switch_to st header;
  let index =
    B.emit_value st "for.index" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
      (Mir.Load index_slot) span
  in
  let limit =
    match iterable.Hir.edesc with
    | Hir.Expr_range (_, Some hi, inclusive) ->
        let hv = E.coerce st (ops.B.expr st hi) (Hir.Ty_int Hir.Usize) span in
        if inclusive then
          B.emit_value st "for.limit" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
            (Mir.Binary
               ( Va_syntax.Ast.Add,
                 hv,
                 B.emit_value st "one" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
                   (Mir.Const (Hir.Lit_int, "1"))
                   span,
                 true ))
            span
        else hv
    | _ -> (
        (* A fixed array value that was not turned into a slice above
           has a static length; Slice_len is only for fat pointers. *)
        match iterable_v.Mir.vty with
        | Hir.Ty_array (Some n, _) ->
            B.emit_value st "for.len" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
              (Mir.Const (Hir.Lit_int, string_of_int n))
              span
        | _ ->
            B.emit_value st "for.len" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
              (Mir.Slice_len iterable_v) span)
  in
  let cond =
    B.emit_value st "for.cond" Hir.Ty_bool Mir.Prov_unknown
      (Mir.Binary (Va_syntax.Ast.Lt, index, limit, false))
      span
  in
  B.terminate st
    (Mir.Branch (cond, body_b.B.bid, [], exit_b.B.bid, [], false))
    span;
  B.switch_to st body_b;
  B.push_scope st;
  let elem =
    match iterable.Hir.edesc with
    | Hir.Expr_range _ -> E.coerce st index elem_ty span
    | _ ->
        let addr =
          B.emit_value st "for.addr" (Hir.Ty_pointer elem_ty)
            iterable_v.Mir.vprov
            (Mir.Index_addr (iterable_v, index))
            span
        in
        B.emit_value st "for.elem" elem_ty iterable_v.Mir.vprov
          (Mir.Load_ptr addr) span
  in
  bind_pattern ops st pat elem;
  let saved_loops = st.B.loops in
  st.B.loops <-
    {
      B.llabel = label;
      lbreak = exit_b.B.bid;
      lcontinue = step_b.B.bid;
      ldefer_count = List.length (B.defer_snapshot st);
      lbreak_ty = Hir.Ty_void;
    }
    :: saved_loops;
  ignore (lower_block ops st body);
  st.B.loops <- saved_loops;
  B.pop_scope st;
  if not (B.is_terminated st) then B.jump_to st step_b [] span;
  B.switch_to st step_b;
  let current =
    B.emit_value st "for.index" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
      (Mir.Load index_slot) span
  in
  let next =
    B.emit_value st "for.next" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
      (Mir.Binary
         ( Va_syntax.Ast.Add,
           current,
           B.emit_value st "one" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
             (Mir.Const (Hir.Lit_int, "1"))
             span,
           true ))
      span
  in
  B.emit st (Mir.Store (index_slot, next)) span;
  B.jump_to st header [] span;
  B.switch_to st exit_b

let lower_fn_item ~target ~fn_names ~global_names ?decls item =
  Lower_hir_module.lower_fn_item ~bind_pattern ~lower_block ~target ~fn_names
    ~global_names ?decls item

let lower_module target m =
  Lower_hir_module.lower_module ~bind_pattern ~lower_block target m
