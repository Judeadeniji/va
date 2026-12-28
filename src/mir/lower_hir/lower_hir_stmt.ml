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
              span
          in
          bind_pattern ops st sub elem)
        pats
  | Hir.Pat_record (_, fields) ->
      List.iter
        (fun (field, (sub : Hir.pattern)) ->
          let elem =
            B.emit_value st field sub.Hir.pty value.Mir.vprov
              (Mir.Extract (value, field))
              span
          in
          bind_pattern ops st sub elem)
        fields
  | Hir.Pat_literal _ | Hir.Pat_range _ | Hir.Pat_path _ | Hir.Pat_invalid -> ()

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
                 match (block.Hir.bty, st.B.ret_ty) with
                 | Hir.Ty_error_union _, _ | _, Hir.Ty_error_union _ ->
                     (* errdefer runs when the block value is an error
                       (D-CTL-6), including final-expression exits.
                       The final value may still need coercion to the
                       function return error union. *)
                     let check_v =
                       match st.B.ret_ty with
                       | Hir.Ty_error_union _ ->
                           E.coerce st v st.B.ret_ty last.Hir.sspan
                       | _ -> coerced
                     in
                     let is_err =
                       B.emit_value st "is_error" Hir.Ty_bool Mir.Prov_unknown
                         (Mir.Is_error check_v) last.Hir.sspan
                     in
                     let err_b = B.new_block st "block.err" [] in
                     let ok_b = B.new_block st "block.ok" [] in
                     B.terminate st
                       (Mir.Branch (is_err, err_b.B.bid, [], ok_b.B.bid, []))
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
  zero st block.Hir.bty block.Hir.bspan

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
        lower_function ~target:st.B.target ~decls:st.B.decls
          ~fn_names:st.B.fn_names ~global_names:st.B.global_names ~name:fname
          ~params:fparams ~ret:fret ~body:fbody ~span:item.Hir.ispan ~test:false
          ~extern_:fextern ~variadic:fvariadic ()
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
             })
          item.Hir.ispan
      in
      B.bind st fname slot;
      let fn_ref =
        B.emit_value st fname slot.Mir.sty Mir.Prov_static
          (Mir.Fn_ref [ fname ]) item.Hir.ispan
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
          | Va_syntax.Ast.Assign -> Va_syntax.Ast.Add
        in
        B.emit_value st "compound" current.Mir.vty Mir.Prov_unknown
          (Mir.Binary (binop, current, rv, true))
          span
  in
  match target with
  | Hir.Target_pattern pat ->
      let value = ops.B.expr st rhs in
      bind_pattern ops st pat value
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
                B.emit st (Mir.Store_ptr (addr, value)) span
              else ignore (ops.B.expr st rhs))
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
              B.emit st (Mir.Store_ptr (addr, value)) span
          | None -> ignore (ops.B.expr st rhs)))

and lower_return ops st stmt expr =
  let span = stmt.Hir.sspan in
  let value =
    match expr with
    | Some e ->
        let v = ops.B.expr st e in
        Some (E.coerce st v st.B.ret_ty span)
    | None -> None
  in
  let entries = B.defer_snapshot st in
  match (value, st.B.ret_ty) with
  | Some v, Hir.Ty_error_union _ ->
      let is_err =
        B.emit_value st "is_error" Hir.Ty_bool Mir.Prov_unknown (Mir.Is_error v)
          span
      in
      let err_block = B.new_block st "return.err" [] in
      let ok_block = B.new_block st "return.ok" [] in
      B.terminate st
        (Mir.Branch (is_err, err_block.B.bid, [], ok_block.B.bid, []))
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
    | _ ->
        B.emit_value st "for.len" (Hir.Ty_int Hir.Usize) Mir.Prov_unknown
          (Mir.Slice_len iterable_v) span
  in
  let cond =
    B.emit_value st "for.cond" Hir.Ty_bool Mir.Prov_unknown
      (Mir.Binary (Va_syntax.Ast.Lt, index, limit, false))
      span
  in
  B.terminate st (Mir.Branch (cond, body_b.B.bid, [], exit_b.B.bid, [])) span;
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

and lower_function ~target ?(decls = []) ~fn_names ~global_names ~name ~params
    ~ret ~body ~span ~test ~extern_ ?(variadic = false) () =
  let st =
    B.create ~target ~ret_ty:ret ~fn_names ~global_names ~decls ~fn_name:name ()
  in
  let ops = make_ops () in
  B.set_unwind_ops st ops;
  let param_values =
    List.map
      (fun (p : Hir.param) ->
        B.fresh_value st
          (Option.value p.Hir.pname ~default:"_")
          p.Hir.pty p.Hir.pspan Mir.Prov_unknown)
      params
  in
  let entry = B.new_block st "entry" param_values in
  B.switch_to st entry;
  List.iter2
    (fun (p : Hir.param) v ->
      match (p.Hir.pname, p.Hir.ppattern) with
      | Some pname, _ ->
          let slot = B.new_slot st pname p.Hir.pty p.Hir.pspan in
          B.bind st pname slot;
          B.emit st (Mir.Store (slot, v)) p.Hir.pspan
      | None, Some pat -> bind_pattern ops st pat v
      | None, None -> ())
    params param_values;
  (match body with
  | Some block ->
      let result = lower_block ops st block in
      if not (B.is_terminated st) then
        let value =
          match ret with
          | Hir.Ty_void | Hir.Ty_never -> None
          | _ -> Some (E.coerce st result ret span)
        in
        B.terminate st (Mir.Return value) span
  | None ->
      let value =
        match ret with
        | Hir.Ty_void | Hir.Ty_never -> None
        | _ -> Some (zero st ret span)
      in
      B.terminate st (Mir.Return value) span);
  let fn =
    {
      Mir.fname = name;
      fparams = param_values;
      fret = ret;
      fslots = B.finish_slots st;
      fblocks = B.finish_blocks st;
      fspan = span;
      ftest = test;
      fextern = extern_;
      fhas_body = body <> None;
      fvariadic = variadic;
    }
  in
  fn :: List.rev st.B.lifted_rev

and make_ops () : B.ops =
  let rec ops : B.ops =
    {
      B.expr = (fun st e -> E.lower_expr ops st e);
      block_value = (fun st b -> lower_block ops st b);
      lift_closure =
        (fun st fn_ty params captures body span ->
          st.B.closure_count <- st.B.closure_count + 1;
          let name =
            "closure." ^ st.B.fn_name ^ "." ^ string_of_int st.B.closure_count
          in
          let env_ty =
            Hir.Ty_pointer
              (Hir.Ty_record (List.map (fun (n, t) -> (n, t, false)) captures))
          in
          let hir_params =
            {
              Hir.pname = Some ".env";
              ppattern = None;
              pty = env_ty;
              prest = false;
              pcomptime = false;
              pspan = span;
            }
            :: List.map
                 (fun (pname, pty) ->
                   {
                     Hir.pname = Some pname;
                     ppattern = None;
                     pty;
                     prest = false;
                     pcomptime = false;
                     pspan = span;
                   })
                 params
          in
          let prologue =
            List.map
              (fun (cname, cty) ->
                {
                  Hir.sdesc =
                    Hir.Stmt_decl
                      {
                        Hir.idesc =
                          Hir.Item_binding
                            {
                              bkind = Hir.Bind_bare;
                              bpattern =
                                {
                                  Hir.pty = cty;
                                  pdesc = Hir.Pat_name cname;
                                  pspan = span;
                                };
                              bty = cty;
                              binit =
                                Some
                                  {
                                    Hir.edesc =
                                      Hir.Expr_field
                                        ( {
                                            Hir.edesc = Hir.Expr_name [ ".env" ];
                                            ety = env_ty;
                                            espan = span;
                                          },
                                          cname );
                                    ety = cty;
                                    espan = span;
                                  };
                              bvis = Hir.Private;
                            };
                        ispan = span;
                      };
                  sspan = span;
                })
              captures
          in
          let body = { body with Hir.bstmts = prologue @ body.Hir.bstmts } in
          let lifted =
            lower_function ~target:st.B.target ~decls:st.B.decls
              ~fn_names:st.B.fn_names ~global_names:st.B.global_names ~name
              ~params:hir_params ~ret:fn_ty.Hir.ret ~body:(Some body) ~span
              ~test:false ~extern_:None ()
          in
          st.B.lifted_rev <- List.rev_append lifted st.B.lifted_rev;
          name);
      control = (fun st e -> Lower_hir_control.lower_control ops st e);
    }
  in
  ops

let lower_fn_item ~target ~fn_names ~global_names ?(decls = [])
    (item : Hir.item) =
  match item.Hir.idesc with
  | Hir.Item_fn { fname; fparams; fret; fbody; fextern; fvariadic; _ } -> (
      match
        lower_function ~target ~decls ~fn_names ~global_names ~name:fname
          ~params:fparams ~ret:fret ~body:fbody ~span:item.Hir.ispan ~test:false
          ~extern_:fextern ~variadic:fvariadic ()
      with
      | fn :: lifted -> (fn, lifted)
      | [] -> assert false)
  | Hir.Item_test { test_name; test_bench; test_body } -> (
      let name = (if test_bench then "bench." else "test.") ^ test_name in
      match
        lower_function ~target ~decls ~fn_names ~global_names ~name ~params:[]
          ~ret:Hir.Ty_void ~body:(Some test_body) ~span:item.Hir.ispan
          ~test:true ~extern_:None ()
      with
      | fn :: lifted -> (fn, lifted)
      | [] -> assert false)
  | Hir.Item_binding { bpattern; bty; binit; _ } -> (
      let name =
        match bpattern.Hir.pdesc with Hir.Pat_name n -> n | _ -> "global"
      in
      let body =
        Option.map
          (fun init ->
            {
              Hir.bstmts =
                [ { Hir.sdesc = Hir.Stmt_expr init; sspan = item.Hir.ispan } ];
              bty;
              bspan = item.Hir.ispan;
            })
          binit
      in
      match
        lower_function ~target ~decls ~fn_names ~global_names
          ~name:("init." ^ name) ~params:[] ~ret:bty ~body ~span:item.Hir.ispan
          ~test:false ~extern_:None ()
      with
      | fn :: lifted -> (fn, lifted)
      | [] -> assert false)
  | Hir.Item_struct _ | Hir.Item_enum _ | Hir.Item_type_alias _
  | Hir.Item_pruned | Hir.Item_invalid ->
      let st =
        B.create ~target ~ret_ty:Hir.Ty_void ~fn_names ~global_names ()
      in
      let entry = B.new_block st "entry" [] in
      B.switch_to st entry;
      B.terminate st (Mir.Return None) item.Hir.ispan;
      ( {
          Mir.fname = "decl";
          fparams = [];
          fret = Hir.Ty_void;
          fslots = [];
          fblocks = B.finish_blocks st;
          fspan = item.Hir.ispan;
          ftest = false;
          fextern = None;
          fhas_body = false;
          fvariadic = false;
        },
        [] )

let lower_module target (m : Hir.module_) : Mir.module_ =
  let fn_names =
    List.filter_map
      (fun (item : Hir.item) ->
        match item.Hir.idesc with
        | Hir.Item_fn { fname; _ } -> Some fname
        | _ -> None)
      m.Hir.mitems
  in
  let globals =
    List.filter_map
      (fun (item : Hir.item) ->
        match item.Hir.idesc with
        | Hir.Item_binding { bpattern; bty; _ } -> (
            match bpattern.Hir.pdesc with
            | Hir.Pat_name name ->
                Some { Mir.gname = name; gty = bty; gspan = item.Hir.ispan }
            | _ -> None)
        | _ -> None)
      m.Hir.mitems
  in
  let global_names = List.map (fun g -> g.Mir.gname) globals in
  let decls =
    List.filter_map
      (fun (item : Hir.item) ->
        match item.Hir.idesc with
        | Hir.Item_struct { sname; sfields; slayout; _ } ->
            Some (Mir.Decl_struct (sname, sfields, slayout))
        | Hir.Item_enum { ename; ebacking; eerror; evariants; _ } ->
            Some (Mir.Decl_enum (ename, ebacking, eerror, evariants))
        | Hir.Item_type_alias { tname; tty; _ } ->
            Some (Mir.Decl_alias (tname, tty))
        | Hir.Item_fn _ | Hir.Item_binding _ | Hir.Item_test _ | Hir.Item_pruned
        | Hir.Item_invalid ->
            None)
      m.Hir.mitems
  in
  let fns =
    List.concat_map
      (fun (item : Hir.item) ->
        match item.Hir.idesc with
        | Hir.Item_struct _ | Hir.Item_enum _ | Hir.Item_type_alias _
        | Hir.Item_pruned | Hir.Item_invalid ->
            []
        | Hir.Item_binding { binit = None; _ } -> []
        | _ ->
            let fn, lifted =
              lower_fn_item ~target ~fn_names ~global_names ~decls item
            in
            fn :: lifted)
      m.Hir.mitems
  in
  let mlink_libs =
    List.concat_map
      (fun (item : Hir.item) ->
        match item.Hir.idesc with
        | Hir.Item_fn { flink_libs; _ } -> flink_libs
        | _ -> [])
      m.Hir.mitems
  in
  { Mir.mfns = fns; mglobals = globals; mdecls = decls; mlink_libs }
