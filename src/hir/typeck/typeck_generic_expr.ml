open Typeck_generic_state
module Ast = Va_syntax.Ast

let rec path_of_expr (e : Ast.expr) : string list option =
  match e.edesc with
  | Ast.Expr_name path -> Some (List.map (fun i -> i.Ast.name) path)
  | Ast.Expr_field (recv, field) ->
      Option.map (fun p -> p @ [ field.name ]) (path_of_expr recv)
  | _ -> None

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
      | None ->
          if List.mem_assoc id.name locals then e
          else
            let names = qualify_path st [ id.name ] in
            if names = [ id.name ] then e
            else mk (Ast.Expr_name (List.map (fun n -> ident n e.espan) names)))
  | Ast.Expr_name path ->
      let names = List.map (fun i -> i.Ast.name) path in
      let qualified =
        match names with
        | head :: _ when List.mem_assoc head locals -> names
        | _ -> qualify_path st names
      in
      if qualified = names then e
      else mk (Ast.Expr_name (List.map (fun n -> ident n e.espan) qualified))
  | Ast.Expr_unary (op, a) -> mk (Ast.Expr_unary (op, go a))
  | Ast.Expr_binary (op, a, b) -> mk (Ast.Expr_binary (op, go a, go b))
  | Ast.Expr_range (lo, hi, incl) ->
      mk (Ast.Expr_range (Option.map go lo, Option.map go hi, incl))
  | Ast.Expr_field (recv, field) -> (
      (* A dotted path rooted at a module alias or a defining-module
         member, such as [mem.AllocError.OutOfMemory] inside a
         template body, must be qualified as a whole so it resolves
         in the importer. Field access on a local value is untouched. *)
      match path_of_expr e with
      | Some (head :: _ as names)
        when (not (List.mem_assoc head locals))
             &&
             match st.env with
             | Some t -> t.tmodule <> st.current_module
             | None -> false ->
          let qualified = qualify_path st names in
          if qualified <> names then
            mk (Ast.Expr_name (List.map (fun n -> ident n e.espan) qualified))
          else mk (Ast.Expr_field (go recv, field))
      | _ -> mk (Ast.Expr_field (go recv, field)))
  | Ast.Expr_tuple_index (recv, idx) -> mk (Ast.Expr_tuple_index (go recv, idx))
  | Ast.Expr_index (recv, idx) -> mk (Ast.Expr_index (go recv, go idx))
  | Ast.Expr_slice (recv, lo, hi, incl) ->
      mk (Ast.Expr_slice (go recv, Option.map go lo, Option.map go hi, incl))
  | Ast.Expr_propagate a -> mk (Ast.Expr_propagate (go a))
  | Ast.Expr_unwrap_optional a -> mk (Ast.Expr_unwrap_optional (go a))
  | Ast.Expr_list elems -> mk (Ast.Expr_list (List.map go elems))
  | Ast.Expr_vec (ty, elems) -> mk (Ast.Expr_vec (ty, List.map go elems))
  | Ast.Expr_record (path, fields) ->
      let path =
        match path with
        | Some [ id ] -> (
            match List.assoc_opt id.name st.aliases with
            | Some { Ast.tdesc = Ast.Ty_name [ target ]; _ } -> Some [ target ]
            | _ ->
                Some
                  (List.map
                     (fun n -> ident n e.espan)
                     (qualify_path st [ id.name ])))
        | Some p ->
            Some
              (List.map
                 (fun n -> ident n e.espan)
                 (qualify_path st (List.map (fun i -> i.Ast.name) p)))
        | None -> None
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
  | Ast.Expr_intrinsic (id, args) when id.name = "name_of" -> (
      match transform_name_of ops st depth subst locals e args with
      | Some folded -> folded
      | None ->
          mk
            (Ast.Expr_intrinsic (id, List.map (fun (a : Ast.expr) -> go a) args))
      )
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
  let call_template t =
    if t.tret_type then (
      error st e.espan
        ("`" ^ t.tdisplay
       ^ "` returns a type, so it cannot be called for a value. Bind it first, \
          for example `const IntList = " ^ t.tdisplay
       ^ "(i32)`, then use `IntList` as a type");
      mk (Ast.Expr_call (go callee, go_args args)))
    else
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
      | None -> mk Ast.Expr_unreachable
  in
  (* Associated constructors: [sync.Mutex(i64).init(alloc, 0)],
     [sync.Once.init(alloc)], [sync.Frozen(T).freeze(alloc, v)],
     [collections.List(i32).init(alloc)],
     [collections.String.on_buf(buf)], [time.Duration.from_seconds(2)].
     The defining functions are prefixed by type ([mutex_init],
     [once_init], [frozen_freeze], [list_init], [string_on_buf],
     [duration_from_seconds]) in the type's module and are
     [pub(package)], so the prefixed spelling is not a public
     free function. *)
  let assoc_call =
    match callee.edesc with
    | Ast.Expr_field (recv, method_id)
      when match recv.edesc with
           | Ast.Expr_call _ -> true
           | _ -> (
               match path_of_expr recv with
               | Some path when List.length path >= 2 ->
                   let owner =
                     match List.rev path with x :: _ -> x | [] -> ""
                   in
                   String.length owner > 0
                   && owner.[0] >= 'A'
                   && owner.[0] <= 'Z'
               | Some [ name ] ->
                   List.mem_assoc name st.structs
                   || List.mem_assoc name st.aliases
               | _ -> false) -> (
        let ctor_name type_name = Some (type_name ^ "$" ^ method_id.name) in
        match recv.edesc with
        | Ast.Expr_call (type_callee, type_call_args) -> (
            match path_of_expr type_callee with
            | Some path -> (
                let type_name =
                  match List.rev path with x :: _ -> x | [] -> ""
                in
                match ctor_name type_name with
                | Some ctor -> (
                    let ctor_path =
                      match List.rev path with
                      | _ :: rest -> List.rev rest @ [ ctor ]
                      | [] -> [ ctor ]
                    in
                    let template =
                      match template_of_path st ctor_path with
                      | Some _ as t -> t
                      | None -> (
                          (* The defining template is [pub(package)]:
                             not an imported path, but reachable
                             through this associated form. Resolve
                             the import alias to its canonical
                             module and look the template up there. *)
                          match ctor_path with
                          | head :: [ ctor ] -> (
                              (* Owner reached through a re-export:
                                 its defining module is the owner
                                 template's module, not the entry. *)
                              let canonical =
                                match template_of_path st path with
                                | Some owner_t -> owner_t.tmodule
                                | None -> List.assoc_opt [ head ] st.alias_paths
                              in
                              match canonical with
                              | Some canonical -> (
                                  match
                                    template_of_key st
                                      (canonical ^ "\x00" ^ ctor)
                                  with
                                  | Some t
                                    when t.tvis = Ast.Pub
                                         || t.tvis = Ast.Pub_package ->
                                      Some t
                                  | _ -> None)
                              | None -> None)
                          | _ -> None)
                    in
                    match template with
                    | Some t ->
                        let targs =
                          List.filter_map
                            (fun (a : Ast.arg) ->
                              ops.type_arg st depth subst a.arg_expr)
                            type_call_args
                        in
                        (* [Map(str, V).str_on_buf] fixes the key
                           type, so the defining template takes
                           only the trailing type arguments. *)
                        let targs =
                          let extra =
                            List.length targs - List.length t.ttype_params
                          in
                          if extra > 0 then
                            List.filteri (fun i _ -> i >= extra) targs
                          else targs
                        in
                        if List.length targs = List.length t.ttype_params then
                          let name =
                            ops.instantiate_fn st depth t targs e.espan
                          in
                          Some
                            (mk
                               (Ast.Expr_call
                                  ( {
                                      Ast.edesc =
                                        Ast.Expr_name
                                          [ ident name callee.espan ];
                                      espan = callee.espan;
                                    },
                                    go_args args )))
                        else None
                    | None -> None)
                | None -> None)
            | None -> None)
        | _ -> (
            match path_of_expr recv with
            | Some path
              when not
                     (match path with
                     | head :: _ -> List.mem_assoc head locals
                     | [] -> false) -> (
                let type_name =
                  match List.rev path with x :: _ -> x | [] -> ""
                in
                match ctor_name type_name with
                | Some ctor ->
                    let ctor_path =
                      match List.rev path with
                      | _ :: rest -> List.rev rest @ [ ctor ]
                      | [] -> [ ctor ]
                    in
                    (* Mark the module segment internal: the
                       defining function is [pub(package)], reached
                       only through this associated form, never by
                       its prefixed spelling in source. *)
                    let ctor_path =
                      match ctor_path with
                      | head :: (_ :: _ as rest) -> ("\x00" ^ head) :: rest
                      | path -> path
                    in
                    Some
                      (mk
                         (Ast.Expr_call
                            ( {
                                Ast.edesc =
                                  Ast.Expr_name
                                    (List.map
                                       (fun n -> ident n callee.espan)
                                       ctor_path);
                                espan = callee.espan;
                              },
                              go_args args )))
                | None -> None)
            | _ -> None))
    | _ -> None
  in
  match assoc_call with
  | Some rewritten -> rewritten
  | None -> (
      match callee.edesc with
      | Ast.Expr_name [ id ] when List.mem_assoc id.name subst ->
          let ty = List.assoc id.name subst in
          mk
            (Ast.Expr_call
               ( { Ast.edesc = Ast.Expr_type ty; espan = callee.espan },
                 go_args args ))
      | _ -> (
          (* Qualified template call: m.max(i32, ...), re.helper.max(...),
         or a bare template from this module or the defining module of
         the template being instantiated. *)
          let path_template =
            match path_of_expr callee with
            | Some path
              when not
                     (match path with
                     | head :: _ -> List.mem_assoc head locals
                     | [] -> false) ->
                template_of_path st path
            | _ -> None
          in
          match path_template with
          | Some t -> call_template t
          | None -> (
              match callee.edesc with
              | Ast.Expr_field (recv, method_id) -> (
                  let recv_is_module =
                    match path_of_expr recv with
                    | Some path -> (
                        List.mem_assoc path st.alias_paths
                        ||
                        match st.env with
                        | Some t ->
                            List.mem_assoc
                              (match path with [ a ] -> a | _ -> "")
                              t.tenv_imports
                        | None -> false)
                    | None -> false
                  in
                  let candidates =
                    if recv_is_module then []
                    else
                      List.filter
                        (fun t ->
                          (t.tname = method_id.name
                          ||
                          (* Method-only generic definitions are
                         prefixed by owner ([mutex_with],
                         [list_deinit], [map_get]) because several
                         owners share method names; the self-type
                         match in [infer_method] selects the right
                         one. They are [pub(package)], so the
                         prefixed spelling is not a public free
                         function. *)
                          String.ends_with ~suffix:("$" ^ method_id.name)
                            t.tname)
                          && (not t.tret_type)
                          && (t.tvis = Ast.Pub || t.tvis = Ast.Pub_package
                             || t.tmodule = st.current_module
                             ||
                             match st.env with
                             | Some env_t -> env_t.tmodule = t.tmodule
                             | None -> false))
                        st.templates
                  in
                  let rec try_candidates = function
                    | [] -> None
                    | t :: rest -> (
                        let diags_before = st.diags in
                        match
                          infer_method ops st depth subst locals t recv args
                            e.espan
                        with
                        | Some result -> Some (t, result)
                        | None ->
                            (* A failed generic candidate is not yet an
                           error: the call may resolve through a
                           non-generic method route, such as a sync
                           atomic [swap] beside generic [mem.swap]. *)
                            st.diags <- diags_before;
                            try_candidates rest)
                  in
                  match try_candidates candidates with
                  | Some (t, (targs, extra_args)) ->
                      let name = ops.instantiate_fn st depth t targs e.espan in
                      let self_is_pointer =
                        List.exists
                          (fun (p : Ast.param) ->
                            match (p.pdesc, p.pty) with
                            | ( Ast.Param_name id,
                                Some { Ast.tdesc = Ast.Ty_pointer _; _ } )
                              when id.name = "self" ->
                                true
                            | _ -> false)
                          t.tsig.params
                      in
                      let recv_expr =
                        let base = go recv in
                        if
                          self_is_pointer
                          &&
                          match receiver_ty ops st locals recv with
                          | Some { Ast.tdesc = Ast.Ty_pointer _; _ } -> false
                          | _ -> true
                        then
                          {
                            Ast.edesc = Ast.Expr_unary (Ast.Addr, base);
                            espan = recv.espan;
                          }
                        else base
                      in
                      let recv_arg : Ast.arg =
                        {
                          Ast.arg_name = None;
                          arg_spread = false;
                          arg_expr = recv_expr;
                          arg_span = recv.espan;
                        }
                      in
                      mk
                        (Ast.Expr_call
                           ( {
                               Ast.edesc =
                                 Ast.Expr_name [ ident name callee.espan ];
                               espan = callee.espan;
                             },
                             recv_arg :: go_args extra_args ))
                  | None -> mk (Ast.Expr_call (go callee, go_args args)))
              | Ast.Expr_type ty ->
                  mk
                    (Ast.Expr_call
                       ( {
                           Ast.edesc = Ast.Expr_type (ops.ty st depth subst ty);
                           espan = callee.espan;
                         },
                         go_args args ))
              | _ -> mk (Ast.Expr_call (go callee, go_args args)))))

and receiver_ty ops st locals (recv : Ast.expr) : Ast.ty option =
  match recv.edesc with
  | Ast.Expr_propagate inner -> (
      match receiver_ty ops st locals inner with
      | Some ty -> (
          match ty.Ast.tdesc with
          | Ast.Ty_union members ->
              List.find_opt
                (fun (m : Ast.ty) ->
                  match m.Ast.tdesc with
                  | Ast.Ty_name path ->
                      let last =
                        match List.rev path with
                        | id :: _ -> id.Ast.name
                        | [] -> ""
                      in
                      not (String.ends_with ~suffix:"Error" last)
                  | _ -> true)
                members
          | _ -> Some ty)
      | None -> None)
  | Ast.Expr_unwrap_optional inner -> (
      match receiver_ty ops st locals inner with
      | Some ty -> (
          match ty.Ast.tdesc with
          | Ast.Ty_optional elem -> Some elem
          | _ -> Some ty)
      | None -> None)
  | Ast.Expr_name [ id ] -> (
      match List.assoc_opt id.name locals with
      | Some _ as ty -> ty
      | None -> (
          match List.assoc_opt id.name st.aliases with
          | Some _ as ty -> ty
          | None -> None))
  | Ast.Expr_tuple_index (inner, index) -> (
      match receiver_ty ops st locals inner with
      | Some ty -> (
          match ty.Ast.tdesc with
          | Ast.Ty_tuple elems -> List.nth_opt elems (int_of_string index)
          | _ -> None)
      | None -> None)
  | Ast.Expr_record (Some path, _) ->
      Some
        {
          Ast.tdesc =
            Ast.Ty_name
              (List.map
                 (fun n -> ident n recv.espan)
                 (qualify_path st (List.map (fun i -> i.Ast.name) path)));
          tspan = recv.espan;
        }
  | Ast.Expr_call (callee, args) -> (
      (* Associated constructor [Owner(T).init(...)]: the result type
         is the owner type, so locals inferred from it carry the type
         arguments for later method calls. *)
      match callee.edesc with
      | Ast.Expr_field (base, _method) -> (
          match base.edesc with
          | Ast.Expr_call (type_callee, type_args) -> (
              match path_of_expr type_callee with
              | Some path ->
                  let targs =
                    List.filter_map
                      (fun (a : Ast.arg) ->
                        match a.arg_expr.edesc with
                        | Ast.Expr_type ty -> Some ty
                        | Ast.Expr_name p ->
                            Some
                              {
                                Ast.tdesc = Ast.Ty_name p;
                                tspan = a.arg_expr.espan;
                              }
                        | _ -> None)
                      type_args
                  in
                  if targs = [] then None
                  else
                    Some
                      {
                        Ast.tdesc =
                          Ast.Ty_applied
                            (List.map (fun n -> ident n recv.espan) path, targs);
                        tspan = recv.espan;
                      }
              | None -> None)
          | _ -> None)
      | _ -> (
          match path_of_expr callee with
          | Some [ name ] when String.contains name '$' -> (
              match String.split_on_char '$' name with
              | owner :: method_name :: _hash :: encoded -> (
                  match
                    List.find_opt
                      (fun t -> t.tname = owner ^ "$" ^ method_name)
                      st.templates
                  with
                  | Some t when List.length encoded = List.length t.ttype_params
                    ->
                      let targs =
                        List.map
                          (fun seg ->
                            {
                              Ast.tdesc = Ast.Ty_name [ ident seg recv.espan ];
                              tspan = recv.espan;
                            })
                          encoded
                      in
                      let subst =
                        List.map2
                          (fun (pname, _) arg -> (pname, arg))
                          t.ttype_params targs
                      in
                      let saved = st.env in
                      st.env <- Some t;
                      let result = Option.map (ops.ty st 0 subst) t.tsig.ret in
                      st.env <- saved;
                      result
                  | _ -> None)
              | _ -> None)
          | Some path -> (
              match template_of_path st path with
              | Some t when not t.tret_type -> (
                  match ops.type_args st 0 [] t args recv.espan with
                  | Some targs ->
                      let subst =
                        List.map2
                          (fun (pname, _) arg -> (pname, arg))
                          t.ttype_params targs
                      in
                      let saved = st.env in
                      st.env <- Some t;
                      let result = Option.map (ops.ty st 0 subst) t.tsig.ret in
                      st.env <- saved;
                      result
                  | None -> None)
              | _ -> None)
          | None -> None))
  | Ast.Expr_field (recv2, field) -> (
      (* Field receiver such as [self.bytes.push(x)]: resolve the
         field type from the struct registry when the base type is
         known, so generic methods on fields infer their type
         arguments. *)
      match receiver_ty ops st locals recv2 with
      | None -> None
      | Some base_ty -> (
          let rec unwrap (ty : Ast.ty) =
            match ty.tdesc with
            | Ast.Ty_pointer inner -> unwrap inner
            | Ast.Ty_name [ id ] -> (
                match List.assoc_opt id.name st.aliases with
                | Some aliased -> unwrap aliased
                | None -> ty)
            | _ -> ty
          in
          match (unwrap base_ty).tdesc with
          | Ast.Ty_name path -> (
              let name =
                match List.rev path with last :: _ -> last.Ast.name | [] -> ""
              in
              match List.assoc_opt name st.structs with
              | Some fields ->
                  Option.map
                    (fun (f : Ast.field) -> f.fty)
                    (List.find_opt
                       (fun (f : Ast.field) -> f.fname.name = field.name)
                       fields)
              | None -> None)
          | _ -> None))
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
            (* Binding a type parameter keeps an alias name as
               written: [List(OptPtr)] and [List(?*i32)] are
               different instantiations, so expanding the alias
               here would select the wrong one. Expansion is only
               for matching an applied pattern against an alias
               of an applied type. *)
            let pat_is_param =
              match pat.tdesc with
              | Ast.Ty_name [ id ] -> List.mem_assoc id.name t.ttype_params
              | _ -> false
            in
            let actual =
              if pat_is_param then actual
              else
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
                let saved = st.env in
                st.env <- Some t;
                let pat_key =
                  Option.map
                    (fun u -> u.tkey)
                    (template_of_path st (List.map (fun i -> i.Ast.name) path))
                in
                st.env <- saved;
                match actual.tdesc with
                | Ast.Ty_applied (apath, aargs)
                  when List.length pargs = List.length aargs
                       && (pat_key
                           = Option.map
                               (fun u -> u.tkey)
                               (template_of_path st
                                  (List.map (fun i -> i.Ast.name) apath))
                          || List.map (fun i -> i.Ast.name) path
                             = List.map (fun i -> i.Ast.name) apath) ->
                    List.for_all2 match_ty pargs aargs
                | Ast.Ty_name [ id ] -> (
                    match List.assoc_opt id.name st.struct_insts with
                    | Some (tkey, targs)
                      when (pat_key = Some tkey
                           || [ tkey ] = List.map (fun i -> i.Ast.name) path)
                           && List.length pargs = List.length targs ->
                        List.for_all2 match_ty pargs targs
                    | _ -> false)
                | _ -> false)
            | Ast.Ty_slice (pc, p) -> (
                match actual.tdesc with
                | Ast.Ty_slice (ac, a) -> pc = ac && match_ty p a
                | _ -> false)
            | Ast.Ty_optional p -> (
                match actual.tdesc with
                | Ast.Ty_optional a -> match_ty p a
                | _ -> false)
            | Ast.Ty_pointer p -> (
                match actual.tdesc with
                | Ast.Ty_pointer a -> match_ty p a
                | _ -> match_ty p actual)
            | Ast.Ty_fn psig -> (
                match actual.tdesc with
                | Ast.Ty_fn asig -> (
                    List.length psig.params = List.length asig.params
                    && List.for_all2
                         (fun (pp : Ast.param) (ap : Ast.param) ->
                           match (pp.pty, ap.pty) with
                           | Some pt, Some at -> match_ty pt at
                           | _ -> true)
                         psig.params asig.params
                    &&
                    match (psig.ret, asig.ret) with
                    | Some pr, Some ar -> match_ty pr ar
                    | _ -> true)
                | _ -> false)
            | Ast.Ty_tuple ps -> (
                match actual.tdesc with
                | Ast.Ty_tuple ats ->
                    List.length ps = List.length ats
                    && List.for_all2 match_ty ps ats
                | _ -> false)
            | Ast.Ty_union ps -> (
                match actual.tdesc with
                | Ast.Ty_union ats ->
                    List.length ps = List.length ats
                    && List.for_all2 match_ty ps ats
                | _ -> false)
            | _ -> encode_ty pat = encode_ty actual
          in
          let matched =
            match self_param with
            | Some { Ast.pty = Some pat; _ } -> match_ty pat recv_ty
            | _ -> false
          in
          (* Remaining type parameters (for example the result type
             [R] of a callback method) bind from the argument types:
             a closure literal's signature, a local's declared type,
             or a call's return type. *)
          (if matched then
             let value_params =
               List.filter
                 (fun (p : Ast.param) ->
                   match p.pdesc with
                   | Ast.Param_name id ->
                       id.name <> "self"
                       && not (List.mem_assoc id.name t.ttype_params)
                   | _ -> false)
                 t.tsig.params
             in
             let arg_ty (e : Ast.expr) : Ast.ty option =
               match e.edesc with
               | Ast.Expr_closure (sig_, _) ->
                   Some { Ast.tdesc = Ast.Ty_fn sig_; tspan = e.espan }
               | Ast.Expr_name [ id ] -> List.assoc_opt id.name locals
               | _ -> receiver_ty ops st locals e
             in
             List.iter2
               (fun (p : Ast.param) (a : Ast.arg) ->
                 match (p.pty, arg_ty a.arg_expr) with
                 | Some pat, Some actual -> ignore (match_ty pat actual)
                 | _ -> ())
               (List.filteri (fun i _ -> i < List.length args) value_params)
               (List.filteri (fun i _ -> i < List.length value_params) args));
          if not matched then (
            error st span
              ("method `" ^ t.tname ^ "` does not apply to a receiver of type `"
             ^ pretty_ty st recv_ty ^ "`. Check the `self` parameter type of `"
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
