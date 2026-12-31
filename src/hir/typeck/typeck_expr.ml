open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types
open Typeck_expr_common

let mk = Typeck_expr_common.mk
let invalid = Typeck_expr_common.invalid
let literal_kind = Typeck_expr_common.literal_kind
let check_assignable = Typeck_expr_common.check_assignable

(* A narrowed place whose declared type wraps the narrowed type in
   exactly the layer [.?] / [?] would remove: [??T] narrowed to [?T],
   or [(T | E) | F] narrowed to [T | E]. The check already removed
   that layer, so the postfix operator is the identity even though
   the narrowed type still looks optional / an error union. A place
   narrowed to [?T] from a plain union keeps the real unwrap. *)
let narrowed_past_layer ctx env (x : Ast.expr) (hx_ty : Hir.ty) ~optional =
  match Typeck_narrow.place_of ctx env x with
  | Some (key, declared, _) -> (
      narrowing_active ctx env key
      &&
      (* The layer the check removed must be the operator's own: a
         [?T | E] narrowed past the error to [?T] still unwraps with
         [.?], and an optional of [T | E] narrowed to [T | E] still
         propagates with [?]. *)
      match (optional, declared) with
      | true, Hir.Ty_optional inner -> inner = hx_ty
      | false, Hir.Ty_error_union (success, _) -> success = hx_ty
      | _ -> false)
  | None -> false

let rec check checker ctx env ~expected (e : Ast.expr) : Hir.expr =
  let span = e.espan in
  match e.edesc with
  | Ast.Expr_literal lit -> check_literal ctx ~expected lit span
  | Ast.Expr_null ->
      (* [null] is only the absent case of an optional. In particular
         a plain [*T] is never null: absence is [?*T], unwrapped to a
         [*T] value after a null check, or with [.?] which panics. *)
      let ty =
        match expected with
        | Some t when T.assignable ctx Hir.Ty_null t -> t
        | Some
            ( Hir.Ty_pointer _ | Hir.Ty_many_pointer _
            | Hir.Ty_sentinel_pointer _ ) ->
            (* Comparing a raw pointer against [null] is a presence
               test, not a value of pointer type: the result stays
               [Ty_null], so assignment, return, and argument checks
               still reject it where a plain pointer is expected. *)
            Hir.Ty_null
        | Some t ->
            error ctx "E0300" span
              ("`null` cannot be used as " ^ Hir_pp.ty_to_string t
             ^ ": `null` is only the absent case of an optional type like \
                `?T`. For a pointer that may be absent, use `?*T` instead of \
                `*T`");
            Hir.Ty_invalid
        | None -> Hir.Ty_null
      in
      mk ty Hir.Expr_null span
  | Ast.Expr_name path -> Typeck_name.check_name ctx env path span
  | Ast.Expr_dot_shorthand id -> (
      match expected with
      | Some (Hir.Ty_named path as ty) ->
          let known =
            match T.enum_variants ctx path with
            | Some (_, variants) ->
                List.exists (fun v -> v.Hir.vname = id.name) variants
            | None -> (
                match builtin_variants path with
                | Some vs -> List.mem id.name vs
                | None -> false)
          in
          if not known then
            error ctx "E0203" span
              ("`" ^ id.name ^ "` is not a variant of " ^ Hir_pp.ty_to_string ty);
          mk ty (Hir.Expr_dot_shorthand id.name) span
      | _ ->
          error ctx "E0203" span
            ("dot shorthand `." ^ id.name
           ^ "` needs an expected type: annotate the binding with the type \
              whose member it is, for example `var p: Point = ." ^ id.name
           ^ "(...)`, or write the type explicitly, for example `Point."
           ^ id.name ^ "(...)` or `List(i32)." ^ id.name ^ "(...)`");
          mk Hir.Ty_invalid (Hir.Expr_dot_shorthand id.name) span)
  | Ast.Expr_unary (op, x) ->
      Typeck_ops.check_unary ctx env ~expected op x span
        ~check_expr:(check checker)
  | Ast.Expr_binary (op, a, b) ->
      Typeck_ops.check_binary ctx env ~expected op a b span
        ~check_expr:(check checker)
  | Ast.Expr_range (a, b, incl) ->
      let expected_elem =
        match expected with Some (Hir.Ty_range t) -> Some t | _ -> None
      in
      let ea = Option.map (check checker ctx env ~expected:expected_elem) a in
      let eb =
        Option.map
          (check checker ctx env
             ~expected:
               (match expected_elem with
               | Some _ as e -> e
               | None -> Option.map (fun (x : Hir.expr) -> x.ety) ea))
          b
      in
      (* A literal endpoint adapts to the other endpoint's type, as in
         binary operations: [0..view.len] is a [usize] range, not an
         [i32] range carrying a [usize] end. Concrete endpoints of
         different types are an error, never a silent mismatch in the
         emitted pair. *)
      let ea =
        match (ea, eb) with
        | Some x, Some y -> Some (Typeck_ops_bits.adapt_literal ctx x y.ety)
        | _ -> ea
      in
      let eb =
        match (ea, eb) with
        | Some x, Some y -> Some (Typeck_ops_bits.adapt_literal ctx y x.ety)
        | _ -> eb
      in
      let elem =
        match (ea, eb) with
        | Some x, Some y ->
            if
              x.ety <> Hir.Ty_invalid && y.ety <> Hir.Ty_invalid
              && not (T.ty_equal x.ety y.ety)
            then
              error ctx "E0305" span
                ("range endpoints have different types: "
               ^ Hir_pp.ty_to_string x.ety ^ " and " ^ Hir_pp.ty_to_string y.ety
               ^ "; both ends of a range must share a type, convert one \
                  explicitly, for example `" ^ Hir_pp.ty_to_string x.ety
               ^ "(value)`");
            x.ety
        | Some x, None -> x.ety
        | None, Some y -> y.ety
        | None, None -> (
            match expected_elem with Some t -> t | None -> Hir.Ty_int Hir.I32)
      in
      mk (Hir.Ty_range elem) (Hir.Expr_range (ea, eb, incl)) span
  | Ast.Expr_call (callee, args) ->
      Typeck_call.check checker ctx env ~expected callee args span
        ~check_expr:(check checker)
  | Ast.Expr_field (recv, id) ->
      Typeck_name.check_field ctx env recv id span ~check_expr:(check checker)
  | Ast.Expr_tuple_index (x, index) ->
      let hx = check checker ctx env ~expected:None x in
      let idx = Option.value (int_of_string_opt index) ~default:(-1) in
      let ty =
        match hx.ety with
        | Hir.Ty_tuple elems when idx >= 0 && idx < List.length elems ->
            List.nth elems idx
        | Hir.Ty_tuple _ | Hir.Ty_range _ ->
            error ctx "E0313" span ("tuple index " ^ index ^ " out of bounds");
            Hir.Ty_invalid
        | t ->
            error ctx "E0313" span
              ("tuple index on non-tuple type " ^ Hir_pp.ty_to_string t);
            Hir.Ty_invalid
      in
      mk ty (Hir.Expr_tuple_index (hx, idx)) span
  | Ast.Expr_index (x, i) ->
      let hx = check checker ctx env ~expected:None x in
      let hi =
        check checker ctx env ~expected:(Some (Hir.Ty_int Hir.Usize)) i
      in
      if not (T.is_int hi.ety) then
        error ctx "E0313" i.espan
          ("index must be an integer, found " ^ Hir_pp.ty_to_string hi.ety);
      let ty =
        match hx.ety with
        | Hir.Ty_slice (elem, _) -> elem
        | Hir.Ty_array (_, elem) -> elem
        | Hir.Ty_vec (elem, _) -> elem
        | Hir.Ty_str -> Hir.Ty_int Hir.U8
        | Hir.Ty_many_pointer elem | Hir.Ty_sentinel_pointer (_, elem) ->
            if ctx.unsafe_depth = 0 then
              error ctx "E0400" span
                "indexing a raw pointer requires an unsafe block";
            elem
        | Hir.Ty_pointer elem -> elem
        | t ->
            error ctx "E0313" span ("cannot index type " ^ Hir_pp.ty_to_string t);
            Hir.Ty_invalid
      in
      mk ty (Hir.Expr_index (hx, hi)) span
  | Ast.Expr_slice (x, a, b, incl) ->
      let hx = check checker ctx env ~expected:None x in
      let ha = Option.map (check checker ctx env ~expected:None) a in
      let hb = Option.map (check checker ctx env ~expected:None) b in
      let ty =
        match hx.ety with
        | Hir.Ty_slice (elem, is_const) ->
            let root_const =
              match root_decl env x with
              | Some (Name_res.Decl_const | Name_res.Decl_comptime_const) ->
                  true
              | _ -> false
            in
            Hir.Ty_slice (elem, is_const || root_const)
        | Hir.Ty_array (_, elem) ->
            let is_const =
              match root_decl env x with
              | Some Name_res.Decl_var | None -> false
              | Some _ -> true
            in
            Hir.Ty_slice (elem, is_const)
        | Hir.Ty_str -> Hir.Ty_str
        | t ->
            error ctx "E0313" span ("cannot slice type " ^ Hir_pp.ty_to_string t);
            Hir.Ty_invalid
      in
      mk ty (Hir.Expr_slice (hx, ha, hb, incl)) span
  | Ast.Expr_propagate x ->
      let hx = check checker ctx env ~expected:None x in
      let ty =
        match hx.ety with
        | t when narrowed_past_layer ctx env x t ~optional:false -> t
        | Hir.Ty_error_union (success, set) ->
            if ctx.in_defer then
              error ctx "E0311" span "postfix `?` is not allowed inside defer";
            (match ctx.ret_ty with
            | Some (Hir.Ty_error_union (_, ret_set)) ->
                if
                  ret_set <> []
                  && not
                       (List.for_all
                          (fun e ->
                            List.exists
                              (fun r ->
                                r = e
                                ||
                                match (r, e) with
                                | [ rm; rn ], [ em; en ] ->
                                    rn = en
                                    && (String.starts_with ~prefix:(rm ^ "/") em
                                       || String.starts_with ~prefix:(em ^ "/")
                                            rm)
                                | _ -> false)
                              ret_set)
                          set)
                then
                  error ctx "E0311" span
                    "propagated error set is not contained in the enclosing \
                     function's error set"
            | Some _ ->
                error ctx "E0311" span
                  "postfix `?` requires the enclosing function to return an \
                   error union T | E"
            | None ->
                error ctx "E0311" span
                  "postfix `?` outside a function returning T | E");
            success
        | Hir.Ty_invalid -> Hir.Ty_invalid
        | t
          when match x.Ast.edesc with
               | Ast.Expr_name [ id ] -> narrowing_active ctx env id.name
               | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, field)
                 ->
                   narrowing_active ctx env (id.name ^ "." ^ field.name)
               | _ -> false ->
            t
        | t ->
            error ctx "E0311" span
              ("postfix `?` on non-error-union type " ^ Hir_pp.ty_to_string t);
            Hir.Ty_invalid
      in
      mk ty (Hir.Expr_propagate hx) span
  | Ast.Expr_unwrap_optional x ->
      let hx = check checker ctx env ~expected:None x in
      let ty =
        match hx.ety with
        | t when narrowed_past_layer ctx env x t ~optional:true -> t
        | Hir.Ty_optional inner -> inner
        | Hir.Ty_invalid -> Hir.Ty_invalid
        | t
          when match x.Ast.edesc with
               | Ast.Expr_name [ id ] -> narrowing_active ctx env id.name
               | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, field)
                 ->
                   narrowing_active ctx env (id.name ^ "." ^ field.name)
               | _ -> false ->
            (* Already narrowed past null by a check: .? is identity. *)
            t
        | t ->
            error ctx "E0312" span
              ("`.?` unwrap on non-optional type " ^ Hir_pp.ty_to_string t);
            Hir.Ty_invalid
      in
      mk ty (Hir.Expr_unwrap_optional hx) span
  | Ast.Expr_list elems ->
      Typeck_ops.check_list ctx env ~expected elems span
        ~check_expr:(check checker)
  | Ast.Expr_vec (ty, lanes) -> (
      match T.resolve_ty ctx ty with
      | Hir.Ty_vec (lane, n) as vty ->
          if List.length lanes <> n then
            error ctx "E0317" span
              (Printf.sprintf
                 "vector literal for %s needs exactly %d lanes, got %d"
                 (Hir_pp.ty_to_string vty) n (List.length lanes));
          let hlanes =
            List.map (check checker ctx env ~expected:(Some lane)) lanes
          in
          mk vty (Hir.Expr_list hlanes) span
      | _ -> mk Hir.Ty_invalid Hir.Expr_invalid span)
  | Ast.Expr_record (name, fields) ->
      Typeck_ops.check_record ctx env ~expected name fields span
        ~check_expr:(check checker)
  | Ast.Expr_block block -> (
      (* An empty {} where an empty record/struct is expected is that
         empty record literal, not a void block. *)
      match (block.bstmts, expected) with
      | [], Some (Hir.Ty_record [] as t) ->
          mk t (Hir.Expr_record (None, [])) span
      | [], None -> mk (Hir.Ty_record []) (Hir.Expr_record (None, [])) span
      | [], Some (Hir.Ty_named path as t)
        when match T.struct_fields ctx path with Some [] -> true | _ -> false ->
          mk t (Hir.Expr_record (Some path, [])) span
      | _ ->
          let hb = checker.block ctx env ~expected block in
          mk hb.Hir.bty (Hir.Expr_block hb) span)
  | Ast.Expr_if ife ->
      Typeck_control.check_if checker ctx env ~expected ife span
        ~check_expr:(check checker)
  | Ast.Expr_switch (scrut, arms) ->
      Typeck_control.check_switch checker ctx env ~expected scrut arms span
        ~check_expr:(check checker)
  | Ast.Expr_while (label, cond, capture, body) ->
      Typeck_control.check_while checker ctx env label cond capture body span
        ~check_expr:(check checker)
  | Ast.Expr_closure (sig_, body) ->
      Typeck_control.check_closure checker ctx env ~expected sig_ body span
        ~check_expr:(check checker)
  | Ast.Expr_intrinsic (id, args) ->
      Typeck_ops.check_intrinsic ctx env ~expected id args span
        ~check_expr:(check checker)
  | Ast.Expr_type ty ->
      let hty = T.resolve_ty ctx ty in
      mk Hir.Ty_type (Hir.Expr_type hty) span
  | Ast.Expr_unsafe block ->
      let hb =
        checker.block
          { ctx with unsafe_depth = ctx.unsafe_depth + 1 }
          env ~expected block
      in
      mk hb.Hir.bty (Hir.Expr_unsafe hb) span
  | Ast.Expr_comptime block -> (
      let hb =
        checker.block { ctx with in_comptime = true } env ~expected block
      in
      (* Fold evaluable comptime blocks to literals (D-MET-1). *)
      match
        if
          Typeck_stmt_const.reads_runtime_local ctx env
            { Ast.edesc = Ast.Expr_comptime block; espan = span }
        then Error None
        else
          Typeck_comptime.eval_result ~consts:ctx.comptime_consts
            ~const_widths:ctx.const_widths ~fns:ctx.comptime_fns
            ~layout:(Typeck_layout.layout_of_ast_ty ctx)
            ~offset:(Typeck_layout.offset_of_ast_ty ctx)
            ~type_pred:(Typeck_mem_gate.type_pred_of_ast ctx)
            ~type_eq:(Typeck_mem_gate.type_eq_of_ast ctx)
            ~vec_shape:(Typeck_layout.vec_shape_of_ast_ty ctx)
            { Ast.edesc = Ast.Expr_comptime block; espan = span }
      with
      | Ok (Typeck_comptime.VInt n) ->
          let ty =
            match expected with
            | Some (Hir.Ty_int _ as t) -> t
            | _ -> Hir.Ty_int Hir.I32
          in
          mk ty (Hir.Expr_literal (Hir.Lit_int, Int64.to_string n)) span
      | Ok (Typeck_comptime.VBool b) ->
          mk Hir.Ty_bool
            (Hir.Expr_literal (Hir.Lit_bool, string_of_bool b))
            span
      | Ok value -> (
          match hir_of_comptime_value ~expected hb.Hir.bty value span with
          | Some e -> e
          | None ->
              error ctx "E0318" span
                "comptime block result is not compile-time representable";
              mk hb.Hir.bty (Hir.Expr_comptime hb) span)
      | Error reason ->
          (* Deferred only when the block references a comptime parameter
             of the enclosing function, whose value is known at each
             specialized call site (D-MET-1). Anything else (runtime
             values, mutable globals, extern calls, division by zero)
             is a compile error, never runtime evaluation. *)
          let references_comptime_param =
            let found = ref false in
            let pat_names (pat : Ast.pattern) =
              let rec go acc (p : Ast.pattern) =
                match p.pat_desc with
                | Ast.Pat_name id -> id.name :: acc
                | Ast.Pat_tuple ps -> List.fold_left go acc ps
                | Ast.Pat_record (_, fields) ->
                    List.fold_left
                      (fun acc (id, sub) ->
                        match sub with
                        | Some p -> go acc p
                        | None -> id.Ast.name :: acc)
                      acc fields
                | Ast.Pat_wildcard | Ast.Pat_literal _ | Ast.Pat_range _
                | Ast.Pat_path _ | Ast.Pat_type _ | Ast.Pat_invalid ->
                    acc
              in
              go [] pat
            in
            let rec walk_expr bound (e : Ast.expr) =
              match e.edesc with
              | Ast.Expr_name [ id ]
                when List.mem id.name ctx.current_comptime_params
                     && not (List.mem id.name bound) ->
                  found := true
              | Ast.Expr_literal _ | Ast.Expr_null | Ast.Expr_name _
              | Ast.Expr_dot_shorthand _ | Ast.Expr_type _
              | Ast.Expr_unreachable | Ast.Expr_invalid ->
                  ()
              | Ast.Expr_unary (_, a) -> walk_expr bound a
              | Ast.Expr_binary (_, a, b) ->
                  walk_expr bound a;
                  walk_expr bound b
              | Ast.Expr_range (lo, hi, _) ->
                  Option.iter (walk_expr bound) lo;
                  Option.iter (walk_expr bound) hi
              | Ast.Expr_call (callee, args) ->
                  walk_expr bound callee;
                  List.iter
                    (fun (a : Ast.arg) -> walk_expr bound a.arg_expr)
                    args
              | Ast.Expr_field (base, _) -> walk_expr bound base
              | Ast.Expr_tuple_index (base, _) -> walk_expr bound base
              | Ast.Expr_index (base, index) ->
                  walk_expr bound base;
                  walk_expr bound index
              | Ast.Expr_slice (base, lo, hi, _) ->
                  walk_expr bound base;
                  Option.iter (walk_expr bound) lo;
                  Option.iter (walk_expr bound) hi
              | Ast.Expr_propagate a | Ast.Expr_unwrap_optional a ->
                  walk_expr bound a
              | Ast.Expr_if ife -> (
                  walk_expr bound ife.if_cond;
                  walk_block bound ife.if_then;
                  match ife.if_else with
                  | Some (Ast.Else_block b) -> walk_block bound b
                  | Some (Ast.Else_if e) -> walk_expr bound e
                  | None -> ())
              | Ast.Expr_switch (scrut, arms) ->
                  walk_expr bound scrut;
                  List.iter
                    (fun (arm : Ast.arm) ->
                      let bound =
                        List.map (fun (i : Ast.ident) -> i.name) arm.arm_payload
                        @ bound
                      in
                      Option.iter (walk_expr bound) arm.arm_guard;
                      walk_block bound arm.arm_body)
                    arms
              | Ast.Expr_while (_, cond, capture, body) ->
                  walk_expr bound cond;
                  let bound =
                    match capture with
                    | Some id -> id.name :: bound
                    | None -> bound
                  in
                  walk_block bound body
              | Ast.Expr_closure (sig_, body) ->
                  let bound =
                    List.concat_map
                      (fun (p : Ast.param) ->
                        match p.pdesc with
                        | Ast.Param_name id -> [ id.name ]
                        | Ast.Param_pattern pat -> pat_names pat
                        | Ast.Param_variadic -> [])
                      sig_.params
                    @ bound
                  in
                  walk_block bound body
              | Ast.Expr_intrinsic (_, args) -> List.iter (walk_expr bound) args
              | Ast.Expr_unsafe blk | Ast.Expr_comptime blk | Ast.Expr_block blk
                ->
                  walk_block bound blk
              | Ast.Expr_list elems -> List.iter (walk_expr bound) elems
              | Ast.Expr_vec (_, elems) -> List.iter (walk_expr bound) elems
              | Ast.Expr_record (_, fields) ->
                  List.iter (fun (_, e) -> walk_expr bound e) fields
              | Ast.Expr_asm (_, operands) ->
                  List.iter (fun (e, _) -> walk_expr bound e) operands
            and walk_block bound (blk : Ast.block) =
              ignore
                (List.fold_left
                   (fun bound (stmt : Ast.stmt) ->
                     match stmt.sdesc with
                     | Ast.Stmt_expr e ->
                         walk_expr bound e;
                         bound
                     | Ast.Stmt_decl
                         {
                           Ast.idesc = Ast.Item_binding { bpattern; binit; _ };
                           _;
                         } ->
                         Option.iter (walk_expr bound) binit;
                         pat_names bpattern @ bound
                     | Ast.Stmt_decl _ -> bound
                     | Ast.Stmt_assign (target, _, e) ->
                         (match target with
                         | Ast.Target_expr place -> walk_expr bound place
                         | Ast.Target_pattern pat -> ignore (pat_names pat));
                         walk_expr bound e;
                         bound
                     | Ast.Stmt_return e ->
                         Option.iter (walk_expr bound) e;
                         bound
                     | Ast.Stmt_break (_, e) ->
                         Option.iter (walk_expr bound) e;
                         bound
                     | Ast.Stmt_continue _ | Ast.Stmt_invalid -> bound
                     | Ast.Stmt_defer e | Ast.Stmt_errdefer e ->
                         walk_expr bound e;
                         bound
                     | Ast.Stmt_for (_, pat, iter, body) ->
                         walk_expr bound iter;
                         walk_block (pat_names pat @ bound) body;
                         bound)
                   bound blk.bstmts)
            in
            walk_block [] block;
            !found
          in
          if not references_comptime_param then
            error ctx "E0318" span
              (match reason with
              | Some msg -> "comptime block cannot be computed: " ^ msg
              | None ->
                  "comptime block is not compile-time evaluable: runtime \
                   values, mutable state, and extern calls cannot appear in \
                   comptime");
          mk hb.Hir.bty (Hir.Expr_comptime hb) span)
  | Ast.Expr_asm (lit, operands) ->
      if ctx.unsafe_depth = 0 then
        error ctx "E0400" span "asm requires an unsafe block";
      let template =
        Option.value
          (Typeck_fmt.decode_string_literal lit.ltext)
          ~default:lit.ltext
      in
      (* Intel syntax on x86 (D-SYS-2): AT&T templates get a plain
         migration diagnostic instead of an LLVM crash. *)
      (match ctx.target.arch with
      | Va_base.Target.X86_64 | Va_base.Target.X86 ->
          let att = ref false in
          String.iteri
            (fun i c ->
              if c = '%' && i + 1 < String.length template then (
                let n = template.[i + 1] in
                if (n >= 'a' && n <= 'z') || (n >= 'A' && n <= 'Z') then
                  att := true;
                if c = '$' && i + 1 < String.length template then
                  let n = template.[i + 1] in
                  if n >= '0' && n <= '9' then att := true))
            template;
          if !att then
            error ctx "E0318" span
              "this asm template looks like AT&T syntax, but VA uses \
               Intel                syntax on x86: write `mov eax, 42`, not \
               `mov $42, %eax`,                and `add {0}, {1}` for operands"
      | _ -> ());
      let hops =
        List.concat_map
          (fun (x, id) ->
            let role = id.Ast.name in
            if not (List.mem role [ "inputs"; "outputs"; "clobbers" ]) then
              error ctx "E0318" span ("unknown asm operand role `" ^ role ^ "`");
            match x.Ast.edesc with
            | Ast.Expr_list elems ->
                List.map
                  (fun e ->
                    (if role = "outputs" then
                       match e.Ast.edesc with
                       | Ast.Expr_name [ _ ] -> ()
                       | _ ->
                           error ctx "E0318" e.Ast.espan
                             "an asm output must be a variable name, \
                              because                              the result \
                              is written back into it; bind \
                              a                              temporary `var` \
                              first");
                    (check checker ctx env ~expected:None e, role))
                  elems
            | _ -> [ (check checker ctx env ~expected:None x, role) ])
          operands
      in
      let hops =
        match List.find_opt (fun (_, role) -> role = "outputs") hops with
        | None -> hops
        | Some (first, _) ->
            List.map
              (fun (e, role) ->
                if role = "inputs" then (
                  match e.Hir.edesc with
                  | Hir.Expr_literal _ ->
                      ({ e with Hir.ety = first.Hir.ety }, role)
                  | _ ->
                      if e.Hir.ety <> first.Hir.ety then
                        error ctx "E0318" e.Hir.espan
                          "asm operands must all have the same type, because \
                           they share registers in the template; convert \
                           explicitly, for example `i64(value)`";
                      (e, role))
                else (e, role))
              hops
      in
      (* Expression mapping: no outputs is void, one output is that
         value, several outputs are a tuple in declaration order. *)
      let output_tys =
        List.filter_map
          (fun (e, role) -> if role = "outputs" then Some e.Hir.ety else None)
          hops
      in
      let result_ty =
        match output_tys with
        | [] -> Hir.Ty_void
        | [ ty ] -> ty
        | tys -> Hir.Ty_tuple tys
      in
      ignore expected;
      mk result_ty (Hir.Expr_asm (template, hops)) span
  | Ast.Expr_unreachable -> mk Hir.Ty_never Hir.Expr_unreachable span
  | Ast.Expr_invalid -> invalid span

and hir_of_comptime_value ~expected ty value span =
  let rec go ty value =
    match (ty, value) with
    | _, Typeck_comptime.VInt n ->
        let t = match ty with Hir.Ty_int _ -> ty | _ -> Hir.Ty_int Hir.I32 in
        Some (mk t (Hir.Expr_literal (Hir.Lit_int, Int64.to_string n)) span)
    | _, Typeck_comptime.VBool b ->
        Some
          (mk Hir.Ty_bool
             (Hir.Expr_literal (Hir.Lit_bool, string_of_bool b))
             span)
    | _, Typeck_comptime.VFloat f ->
        let t = match ty with Hir.Ty_float _ -> ty | _ -> Hir.Ty_float 64 in
        Some
          (mk t
             (Hir.Expr_literal (Hir.Lit_float, Printf.sprintf "%.17g" f))
             span)
    | _, Typeck_comptime.VStr str ->
        Some
          (mk Hir.Ty_str
             (Hir.Expr_literal (Hir.Lit_string, Printf.sprintf "%S" str))
             span)
    | Hir.Ty_vec (lane, _), Typeck_comptime.VVec (_, elems)
    | Hir.Ty_vec (lane, _), Typeck_comptime.VArray elems ->
        let helems = List.map (fun v -> go lane v) elems in
        if List.exists Option.is_none helems then None
        else Some (mk ty (Hir.Expr_list (List.filter_map Fun.id helems)) span)
    | Hir.Ty_array (n, elem), Typeck_comptime.VArray elems ->
        let helems = List.map (fun v -> go elem v) elems in
        if List.exists Option.is_none helems then None
        else
          Some
            (mk
               (Hir.Ty_array (n, elem))
               (Hir.Expr_list (List.filter_map Fun.id helems))
               span)
    | Hir.Ty_slice (elem, const_), Typeck_comptime.VArray elems ->
        let helems = List.map (fun v -> go elem v) elems in
        if List.exists Option.is_none helems then None
        else
          Some
            (mk
               (Hir.Ty_slice (elem, const_))
               (Hir.Expr_list (List.filter_map Fun.id helems))
               span)
    | Hir.Ty_tuple tys, Typeck_comptime.VArray elems
      when List.length tys = List.length elems ->
        let helems = List.map2 go tys elems in
        if List.exists Option.is_none helems then None
        else Some (mk ty (Hir.Expr_list (List.filter_map Fun.id helems)) span)
    | _, Typeck_comptime.VRecord (name, fields) ->
        let hfields =
          List.map
            (fun (fname, v) ->
              Option.map (fun e -> (fname, e)) (go Hir.Ty_invalid v))
            fields
        in
        if List.exists Option.is_none hfields then None
        else
          Some
            (mk ty
               (Hir.Expr_record
                  ( Option.map (String.split_on_char '.') name,
                    List.filter_map Fun.id hfields ))
               span)
    | _, Typeck_comptime.VVec (_, elems) | _, Typeck_comptime.VArray elems ->
        let helems = List.map (fun v -> go Hir.Ty_invalid v) elems in
        if List.exists Option.is_none helems then None
        else
          let helems = List.filter_map Fun.id helems in
          let elem_ty =
            match helems with e :: _ -> e.Hir.ety | [] -> Hir.Ty_invalid
          in
          Some
            (mk
               (Hir.Ty_array (Some (List.length helems), elem_ty))
               (Hir.Expr_list helems) span)
  in
  ignore expected;
  go ty value

and check_literal ctx ~expected (lit : Ast.literal) span =
  (* A literal in an optional or error-union position takes the payload
     type, matching how a payload value is assignable to the wrapper:
     [const x: ?u64 = 5] types the literal u64, not i32. *)
  let rec payload_ty = function
    | Hir.Ty_optional inner -> payload_ty inner
    | Hir.Ty_error_union (success, _) -> payload_ty success
    | t -> t
  in
  let expected = Option.map payload_ty expected in
  let kind = literal_kind lit.lkind in
  let ty =
    match lit.lkind with
    | Ast.Lit_int -> (
        match expected with
        | Some (Hir.Ty_union members)
          when List.exists
                 (function Hir.Ty_literal t -> t = lit.ltext | _ -> false)
                 members ->
            Hir.Ty_literal lit.ltext
        | Some (Hir.Ty_literal t) when t = lit.ltext -> Hir.Ty_literal t
        | Some (Hir.Ty_int width) ->
            if not (T.int_literal_fits lit.ltext width) then
              error ctx "E0306" span
                ("integer literal " ^ lit.ltext ^ " does not fit in "
                ^ Hir_pp.ty_to_string (Hir.Ty_int width));
            Hir.Ty_int width
        | Some (Hir.Ty_float _) ->
            error ctx "E0300" span
              "integer literal where a float is expected; no implicit \
               int-to-float conversion";
            Hir.Ty_int Hir.I32
        | None -> (
            (* No expected type (a cast argument, a bare binding):
               i32 by default, widening by value so a large literal
               is never silently truncated (D-TYP-1). *)
            match T.int_literal_default_width lit.ltext with
            | Some width -> Hir.Ty_int width
            | None ->
                error ctx "E0306" span
                  ("integer literal " ^ lit.ltext ^ " does not fit in u64");
                Hir.Ty_int Hir.U64)
        | Some _ -> Hir.Ty_int Hir.I32)
    | Ast.Lit_float -> (
        match expected with
        | Some (Hir.Ty_float 32) -> Hir.Ty_float 32
        | Some (Hir.Ty_int _) ->
            error ctx "E0300" span
              "float literal where an integer is expected; no implicit \
               float-to-int conversion";
            Hir.Ty_float 64
        | _ -> Hir.Ty_float 64)
    | Ast.Lit_string | Ast.Lit_raw_string | Ast.Lit_fenced_string -> (
        match expected with
        | Some (Hir.Ty_union members)
          when List.exists
                 (function Hir.Ty_literal t -> t = lit.ltext | _ -> false)
                 members ->
            Hir.Ty_literal lit.ltext
        | Some (Hir.Ty_literal t) when t = lit.ltext -> Hir.Ty_literal t
        | Some (Hir.Ty_sentinel_pointer (_, Hir.Ty_int Hir.U8) as t) -> t
        | Some (Hir.Ty_many_pointer (Hir.Ty_int Hir.U8) as t) -> t
        | _ -> Hir.Ty_str)
    | Ast.Lit_char -> Hir.Ty_char
    | Ast.Lit_bool -> (
        match expected with
        | Some (Hir.Ty_union members)
          when List.exists
                 (function Hir.Ty_literal t -> t = lit.ltext | _ -> false)
                 members ->
            Hir.Ty_literal lit.ltext
        | Some (Hir.Ty_literal t) when t = lit.ltext -> Hir.Ty_literal t
        | _ -> Hir.Ty_bool)
  in
  mk ty (Hir.Expr_literal (kind, lit.ltext)) span
