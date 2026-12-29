open Typeck_generic_state
module Ast = Va_syntax.Ast

let rec transform_expr ops st depth subst (locals : locals) (e : Ast.expr) :
    Ast.expr =
  let mk desc = { Ast.edesc = desc; espan = e.espan } in
  let go = ops.expr st depth subst locals in
  match e.edesc with
  | Ast.Expr_literal _ | Ast.Expr_null | Ast.Expr_dot_shorthand _
  | Ast.Expr_unreachable | Ast.Expr_invalid ->
      e
  | Ast.Expr_name [ id ] -> (
      match List.assoc_opt id.name subst with
      | Some ty -> mk (Ast.Expr_type ty)
      | None -> e)
  | Ast.Expr_name _ -> e
  | Ast.Expr_unary (op, a) -> mk (Ast.Expr_unary (op, go a))
  | Ast.Expr_binary (op, a, b) -> mk (Ast.Expr_binary (op, go a, go b))
  | Ast.Expr_range (lo, hi, incl) ->
      mk (Ast.Expr_range (Option.map go lo, Option.map go hi, incl))
  | Ast.Expr_field (recv, field) -> mk (Ast.Expr_field (go recv, field))
  | Ast.Expr_tuple_index (recv, idx) -> mk (Ast.Expr_tuple_index (go recv, idx))
  | Ast.Expr_index (recv, idx) -> mk (Ast.Expr_index (go recv, go idx))
  | Ast.Expr_slice (recv, lo, hi, incl) ->
      mk (Ast.Expr_slice (go recv, Option.map go lo, Option.map go hi, incl))
  | Ast.Expr_propagate a -> mk (Ast.Expr_propagate (go a))
  | Ast.Expr_unwrap_optional a -> mk (Ast.Expr_unwrap_optional (go a))
  | Ast.Expr_list elems -> mk (Ast.Expr_list (List.map go elems))
  | Ast.Expr_record (path, fields) ->
      let path =
        match path with
        | Some [ id ] -> (
            match List.assoc_opt id.name st.aliases with
            | Some { Ast.tdesc = Ast.Ty_name [ target ]; _ } -> Some [ target ]
            | _ -> path)
        | _ -> path
      in
      mk (Ast.Expr_record (path, List.map (fun (id, v) -> (id, go v)) fields))
  | Ast.Expr_block b -> mk (Ast.Expr_block (ops.block st depth subst locals b))
  | Ast.Expr_if ife ->
      mk
        (Ast.Expr_if
           {
             ife with
             Ast.if_cond = go ife.if_cond;
             if_then = ops.block st depth subst locals ife.if_then;
             if_else =
               Option.map
                 (function
                   | Ast.Else_block b ->
                       Ast.Else_block (ops.block st depth subst locals b)
                   | Ast.Else_if e2 -> Ast.Else_if (go e2))
                 ife.if_else;
           })
  | Ast.Expr_switch (scrut, arms) ->
      mk
        (Ast.Expr_switch
           ( go scrut,
             List.map
               (fun (arm : Ast.arm) ->
                 {
                   arm with
                   Ast.arm_pat =
                     Option.map (ops.pattern st depth subst) arm.arm_pat;
                   arm_guard = Option.map go arm.arm_guard;
                   arm_body = ops.block st depth subst locals arm.arm_body;
                 })
               arms ))
  | Ast.Expr_while (label, cond, capture, body) ->
      mk
        (Ast.Expr_while
           (label, go cond, capture, ops.block st depth subst locals body))
  | Ast.Expr_closure (sig_, body) ->
      if type_params_of sig_ <> [] then
        error st e.espan
          "a closure cannot take a `T: type` parameter. Type functions must be \
           named declarations at module level, for example `fn max(T: type, a: \
           T, b: T): T`";
      mk
        (Ast.Expr_closure
           (ops.sig_ st depth subst sig_, ops.block st depth subst locals body))
  | Ast.Expr_intrinsic (id, args) ->
      mk
        (Ast.Expr_intrinsic
           ( id,
             List.map
               (fun (a : Ast.expr) ->
                 match a.edesc with
                 | Ast.Expr_type ty ->
                     {
                       Ast.edesc = Ast.Expr_type (ops.ty st depth subst ty);
                       espan = a.espan;
                     }
                 | Ast.Expr_name [ tid ] when List.mem_assoc tid.name subst ->
                     {
                       Ast.edesc = Ast.Expr_type (List.assoc tid.name subst);
                       espan = a.espan;
                     }
                 | _ -> go a)
               args ))
  | Ast.Expr_type ty -> mk (Ast.Expr_type (ops.ty st depth subst ty))
  | Ast.Expr_unsafe b ->
      mk (Ast.Expr_unsafe (ops.block st depth subst locals b))
  | Ast.Expr_comptime b ->
      mk (Ast.Expr_comptime (ops.block st depth subst locals b))
  | Ast.Expr_asm (template, operands) ->
      mk
        (Ast.Expr_asm
           (template, List.map (fun (v, name) -> (go v, name)) operands))
  | Ast.Expr_call (callee, args) ->
      transform_call ops st depth subst locals e callee args

and transform_call ops st depth subst locals (e : Ast.expr) callee args :
    Ast.expr =
  let mk desc = { Ast.edesc = desc; espan = e.espan } in
  let go = ops.expr st depth subst locals in
  let go_args args =
    List.map (fun (a : Ast.arg) -> { a with Ast.arg_expr = go a.arg_expr }) args
  in
  match callee.edesc with
  | Ast.Expr_name [ id ] -> (
      match List.assoc_opt id.name subst with
      | Some ty ->
          (* Conversion through a type parameter: T(value). *)
          mk
            (Ast.Expr_call
               ( { Ast.edesc = Ast.Expr_type ty; espan = callee.espan },
                 go_args args ))
      | None -> (
          match template_of st id.name with
          | Some t when t.tret_type ->
              error st e.espan
                ("`" ^ id.name
               ^ "` returns a type, so it cannot be called for a value. Bind \
                  it first, for example `const IntList = " ^ id.name
               ^ "(i32)`, then use `IntList` as a type");
              mk (Ast.Expr_call (callee, go_args args))
          | Some t -> (
              match ops.type_args st depth subst t args e.espan with
              | Some targs ->
                  let name = ops.instantiate_fn st depth t targs e.espan in
                  mk
                    (Ast.Expr_call
                       ( {
                           Ast.edesc = Ast.Expr_name [ ident name callee.espan ];
                           espan = callee.espan;
                         },
                         go_args (ops.value_args t args) ))
              | None -> mk Ast.Expr_unreachable)
          | None -> mk (Ast.Expr_call (go callee, go_args args))))
  | Ast.Expr_field (recv, method_id) -> (
      match template_of st method_id.name with
      | Some t when not t.tret_type -> (
          match infer_method ops st depth subst locals t recv args e.espan with
          | Some (targs, extra_args) ->
              let name = ops.instantiate_fn st depth t targs e.espan in
              let recv_arg : Ast.arg =
                {
                  Ast.arg_name = None;
                  arg_spread = false;
                  arg_expr = go recv;
                  arg_span = recv.espan;
                }
              in
              mk
                (Ast.Expr_call
                   ( {
                       Ast.edesc = Ast.Expr_name [ ident name callee.espan ];
                       espan = callee.espan;
                     },
                     recv_arg :: go_args extra_args ))
          | None -> mk (Ast.Expr_call (go callee, go_args args)))
      | _ -> mk (Ast.Expr_call (go callee, go_args args)))
  | Ast.Expr_type ty ->
      mk
        (Ast.Expr_call
           ( {
               Ast.edesc = Ast.Expr_type (ops.ty st depth subst ty);
               espan = callee.espan;
             },
             go_args args ))
  | _ -> mk (Ast.Expr_call (go callee, go_args args))

and receiver_ty ops st locals (recv : Ast.expr) : Ast.ty option =
  match recv.edesc with
  | Ast.Expr_name [ id ] -> List.assoc_opt id.name locals
  | Ast.Expr_record (Some [ id ], _) -> Some (ty_name id.name recv.espan)
  | Ast.Expr_call (callee, args) -> (
      match callee.edesc with
      | Ast.Expr_name [ id ] -> (
          match template_of st id.name with
          | Some t when not t.tret_type -> (
              match ops.type_args st 0 [] t args recv.espan with
              | Some targs ->
                  let subst =
                    List.map2
                      (fun (pname, _) arg -> (pname, arg))
                      t.ttype_params targs
                  in
                  Option.map (ops.ty st 0 subst) t.tsig.ret
              | None -> None)
          | _ -> None)
      | _ -> None)
  | _ -> None

and infer_method ops st depth subst locals (t : template) recv args span :
    (Ast.ty list * Ast.arg list) option =
  (* Explicit type arguments on a method call: xs.len(i32). *)
  let explicit =
    if List.length args >= List.length t.ttype_params then
      let head =
        List.filteri (fun i _ -> i < List.length t.ttype_params) args
      in
      if
        List.for_all
          (fun (a : Ast.arg) -> ops.type_arg st depth subst a.arg_expr <> None)
          head
        && List.exists
             (fun (a : Ast.arg) ->
               match a.arg_expr.edesc with
               | Ast.Expr_name [ id ] ->
                   List.mem id.name
                     [
                       "i8";
                       "i16";
                       "i32";
                       "i64";
                       "isize";
                       "u8";
                       "u16";
                       "u32";
                       "u64";
                       "usize";
                       "f32";
                       "f64";
                       "bool";
                       "char";
                       "str";
                       "void";
                     ]
                   || List.mem_assoc id.name st.structs
                   || List.mem_assoc id.name st.aliases
               | Ast.Expr_type _ -> true
               | _ -> false)
             head
      then Some head
      else None
    else None
  in
  match explicit with
  | Some head -> (
      match ops.type_args st depth subst t head span with
      | Some targs ->
          Some
            ( targs,
              List.filteri (fun i _ -> i >= List.length t.ttype_params) args )
      | None -> None)
  | None -> (
      match receiver_ty ops st locals recv with
      | None ->
          error st span
            ("cannot tell the type argument for method `" ^ t.tname
           ^ "` from the receiver. Call it as a function instead, for example `"
           ^ t.tname ^ "(i32, receiver)`");
          None
      | Some recv_ty ->
          let self_param =
            List.find_opt
              (fun (p : Ast.param) ->
                match p.pdesc with
                | Ast.Param_name id -> id.name = "self"
                | _ -> false)
              t.tsig.params
          in
          let bindings = ref [] in
          let rec match_ty (pat : Ast.ty) (actual : Ast.ty) : bool =
            let actual =
              match actual.tdesc with
              | Ast.Ty_name [ id ] -> (
                  match List.assoc_opt id.name st.aliases with
                  | Some aliased -> aliased
                  | None -> actual)
              | _ -> actual
            in
            match pat.tdesc with
            | Ast.Ty_name [ id ] when List.mem_assoc id.name t.ttype_params ->
                bindings := (id.name, actual) :: !bindings;
                true
            | Ast.Ty_applied (path, pargs) -> (
                match actual.tdesc with
                | Ast.Ty_applied (apath, aargs)
                  when List.map (fun i -> i.Ast.name) path
                       = List.map (fun i -> i.Ast.name) apath
                       && List.length pargs = List.length aargs ->
                    List.for_all2 match_ty pargs aargs
                | Ast.Ty_name [ id ] -> (
                    match List.assoc_opt id.name st.struct_insts with
                    | Some (tname, targs)
                      when [ tname ] = List.map (fun i -> i.Ast.name) path
                           && List.length pargs = List.length targs ->
                        List.for_all2 match_ty pargs targs
                    | _ -> false)
                | _ -> false)
            | Ast.Ty_slice p -> (
                match actual.tdesc with
                | Ast.Ty_slice a -> match_ty p a
                | _ -> false)
            | Ast.Ty_optional p -> (
                match actual.tdesc with
                | Ast.Ty_optional a -> match_ty p a
                | _ -> false)
            | Ast.Ty_pointer p -> (
                match actual.tdesc with
                | Ast.Ty_pointer a -> match_ty p a
                | _ -> false)
            | _ -> encode_ty pat = encode_ty actual
          in
          let matched =
            match self_param with
            | Some { Ast.pty = Some pat; _ } -> match_ty pat recv_ty
            | _ -> false
          in
          if not matched then (
            error st span
              ("method `" ^ t.tname ^ "` does not apply to a receiver of type `"
             ^ pretty_ty recv_ty ^ "`. Check the `self` parameter type of `"
             ^ t.tname ^ "`");
            None)
          else
            let targs =
              List.map
                (fun (pname, _) ->
                  match List.assoc_opt pname !bindings with
                  | Some ty -> ty
                  | None -> ty_name "i32" span)
                t.ttype_params
            in
            if
              List.exists
                (fun (pname, _) -> not (List.mem_assoc pname !bindings))
                t.ttype_params
            then (
              error st span
                ("cannot tell every type argument for method `" ^ t.tname
               ^ "` from the receiver. Call it as a function instead, for \
                  example `" ^ t.tname ^ "(i32, receiver)`");
              None)
            else Some (targs, args))
