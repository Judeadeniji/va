open Typeck_generic_state
module Ast = Va_syntax.Ast

let template_of_callee st (callee : Ast.expr) =
  let rec path_of (e : Ast.expr) =
    match e.edesc with
    | Ast.Expr_name path -> Some (List.map (fun i -> i.Ast.name) path)
    | Ast.Expr_field (recv, field) ->
        Option.map (fun p -> p @ [ field.name ]) (path_of recv)
    | _ -> None
  in
  match path_of callee with
  | Some path -> template_of_path st path
  | None -> None

let rec transform_block_expected ops st depth subst (locals : locals)
    (expected : Ast.ty option) (b : Ast.block) : Ast.block =
  let rec go locals acc = function
    | [] -> List.rev acc
    | [ s ] ->
        let _, stmts =
          transform_stmt_expected ops st depth subst locals expected s
        in
        List.rev_append stmts acc |> List.rev
    | (s : Ast.stmt) :: rest ->
        let locals, stmts = transform_stmt ops st depth subst locals s in
        go locals (List.rev_append stmts acc) rest
  in
  { b with Ast.bstmts = go locals [] b.bstmts }

and transform_block ops st depth subst locals b =
  transform_block_expected ops st depth subst locals None b

and transform_stmt_expected ops st depth subst locals expected (s : Ast.stmt) :
    locals * Ast.stmt list =
  let mk desc = { s with Ast.sdesc = desc } in
  let go = ops.expr st depth subst locals in
  match s.sdesc with
  | Ast.Stmt_decl item -> (
      match item.idesc with
      | Ast.Item_fn f when type_params_of f.fsig <> [] ->
          error st item.ispan
            "a type function must be declared at module level, not inside a \
             function. Move it out, for example `fn max(T: type, a: T, b: T): \
             T` at the top level";
          (locals, [ mk (Ast.Stmt_decl item) ])
      | Ast.Item_binding binding -> (
          match type_binding_item ops st depth subst binding s.sspan with
          | Some alias_item -> (locals, [ mk (Ast.Stmt_decl alias_item) ])
          | None ->
              let orig_binding = binding in
              let binding, extra =
                transform_binding ops st depth subst locals binding s.sspan
              in
              let locals_binding =
                (* Keep the written annotation and initializer for
                   local type tracking: the transformed forms carry
                   instantiation names that lose the module qualifier
                   reassignment shorthand needs. *)
                {
                  binding with
                  Ast.bty =
                    (match orig_binding.bty with
                    | Some _ as t -> t
                    | None -> binding.bty);
                  binit =
                    (match orig_binding.binit with
                    | Some _ as i -> i
                    | None -> binding.binit);
                }
              in
              let locals =
                match locals_binding.bpattern.pat_desc with
                | Ast.Pat_name id -> (
                    match locals_binding.binit with
                    | Some init
                      when ops.receiver_ty st subst locals init <> None -> (
                        match ops.receiver_ty st subst locals init with
                        | Some ty ->
                            let ty =
                              match ty.Ast.tdesc with
                              | Ast.Ty_union members -> (
                                  match
                                    List.find_opt
                                      (fun (m : Ast.ty) ->
                                        match m.Ast.tdesc with
                                        | Ast.Ty_name path ->
                                            let last =
                                              match List.rev path with
                                              | id :: _ -> id.Ast.name
                                              | [] -> ""
                                            in
                                            not
                                              (String.ends_with ~suffix:"Error"
                                                 last)
                                        | _ -> true)
                                      members
                                  with
                                  | Some payload -> payload
                                  | None -> ty)
                              | _ -> ty
                            in
                            (id.name, subst_written_ty subst ty) :: locals
                        | None -> locals)
                    | _ -> (
                        match locals_binding.bty with
                        | Some ty ->
                            (id.name, subst_written_ty subst ty) :: locals
                        | None -> locals))
                | Ast.Pat_tuple _ | Ast.Pat_record _ -> (
                    (* Destructured bindings carry element and field
                       types, so generic methods on them infer. *)
                    let init_ty =
                      match locals_binding.binit with
                      | Some init -> ops.receiver_ty st subst locals init
                      | None -> locals_binding.bty
                    in
                    match init_ty with
                    | None -> locals
                    | Some init_ty ->
                        let rec collect (pat : Ast.pattern) (ty : Ast.ty) acc =
                          match (pat.pat_desc, ty.Ast.tdesc) with
                          | Ast.Pat_name id, _ ->
                              (id.name, subst_written_ty subst ty) :: acc
                          | Ast.Pat_tuple pats, Ast.Ty_tuple elems
                            when List.length pats = List.length elems ->
                              List.fold_left2
                                (fun acc pat elem -> collect pat elem acc)
                                acc pats elems
                          | Ast.Pat_record (_, fields), _ ->
                              List.fold_left
                                (fun acc (field, sub) ->
                                  match
                                    match
                                      Typeck_generic_imported.lookup_field_ty st
                                        ty field.Ast.name
                                    with
                                    | Some _ as found -> found
                                    | None -> (
                                        match ty.Ast.tdesc with
                                        | Ast.Ty_name path -> (
                                            let name =
                                              match List.rev path with
                                              | last :: _ -> last.Ast.name
                                              | [] -> ""
                                            in
                                            match
                                              List.assoc_opt name st.structs
                                            with
                                            | Some fields ->
                                                Option.map
                                                  (fun (f : Ast.field) -> f.fty)
                                                  (List.find_opt
                                                     (fun (f : Ast.field) ->
                                                       f.fname.name
                                                       = field.Ast.name)
                                                     fields)
                                            | None -> None)
                                        | _ -> None)
                                  with
                                  | Some field_ty -> (
                                      match sub with
                                      | Some sub -> collect sub field_ty acc
                                      | None ->
                                          ( field.Ast.name,
                                            subst_written_ty subst field_ty )
                                          :: acc)
                                  | None -> acc)
                                acc fields
                          | _ -> acc
                        in
                        collect locals_binding.bpattern init_ty locals)
                | _ -> locals
              in
              ( locals,
                extra
                @ [
                    mk
                      (Ast.Stmt_decl
                         { item with Ast.idesc = Ast.Item_binding binding });
                  ] ))
      | _ ->
          ( locals,
            [ mk (Ast.Stmt_decl (transform_item ops st depth subst item)) ] ))
  | Ast.Stmt_expr e ->
      ( locals,
        [
          mk
            (Ast.Stmt_expr (ops.expr_expected st depth subst locals expected e));
        ] )
  | Ast.Stmt_assign (target, op, value) ->
      let target_ty =
        match target with
        | Ast.Target_expr e -> (
            match e.edesc with
            | Ast.Expr_index (base, _) -> (
                match ops.receiver_ty st subst locals base with
                | Some { Ast.tdesc = Ast.Ty_slice (_, elem); _ }
                | Some { Ast.tdesc = Ast.Ty_array (_, elem); _ } ->
                    Some elem
                | _ -> None)
            | Ast.Expr_unary (Ast.Deref, inner) -> (
                match ops.receiver_ty st subst locals inner with
                | Some { Ast.tdesc = Ast.Ty_pointer elem; _ } -> Some elem
                | _ -> None)
            | _ -> ops.receiver_ty st subst locals e)
        | Ast.Target_pattern _ -> None
      in
      let target =
        match target with
        | Ast.Target_expr e -> Ast.Target_expr (go e)
        | Ast.Target_pattern pat ->
            Ast.Target_pattern (ops.pattern st depth subst pat)
      in
      ( locals,
        [
          mk
            (Ast.Stmt_assign
               ( target,
                 op,
                 ops.expr_expected st depth subst locals
                   (match op with Ast.Assign -> target_ty | _ -> None)
                   value ));
        ] )
  | Ast.Stmt_return e ->
      ( locals,
        [
          mk
            (Ast.Stmt_return
               (Option.map
                  (ops.expr_expected st depth subst locals st.ret_ty)
                  e));
        ] )
  | Ast.Stmt_break (label, e) ->
      (locals, [ mk (Ast.Stmt_break (label, Option.map go e)) ])
  | Ast.Stmt_continue _ | Ast.Stmt_invalid -> (locals, [ s ])
  | Ast.Stmt_defer e -> (locals, [ mk (Ast.Stmt_defer (go e)) ])
  | Ast.Stmt_errdefer e -> (locals, [ mk (Ast.Stmt_errdefer (go e)) ])
  | Ast.Stmt_for (label, pat, iter, body) ->
      ( locals,
        [
          mk
            (Ast.Stmt_for
               ( label,
                 ops.pattern st depth subst pat,
                 go iter,
                 transform_block ops st depth subst locals body ));
        ] )

and transform_stmt ops st depth subst locals s =
  transform_stmt_expected ops st depth subst locals None s

and type_binding_item ops st depth subst (binding : Ast.binding) span :
    Ast.item option =
  match binding.binit with
  | Some init -> (
      match init.edesc with
      | Ast.Expr_call (callee, args) -> (
          match template_of_callee st callee with
          | Some t when t.tret_type -> (
              match binding.bpattern.pat_desc with
              | Ast.Pat_name name_id -> (
                  match ops.type_args st depth subst t args init.espan with
                  | Some targs ->
                      let ty =
                        ops.instantiate_type st depth t targs init.espan
                      in
                      st.aliases <- (name_id.name, ty) :: st.aliases;
                      Some
                        {
                          Ast.idesc =
                            Ast.Item_type_alias
                              { tname = name_id; tvis = binding.bvis; tty = ty };
                          ispan = span;
                          iattrs = [];
                          idocs = [];
                        }
                  | None -> None)
              | _ ->
                  error st span
                    "a type function result must be bound to one name, for \
                     example `const IntList = List(i32)`";
                  None)
          | _ -> None)
      | _ -> None)
  | None -> None

and transform_binding ops st depth subst locals (binding : Ast.binding) span :
    Ast.binding * Ast.stmt list =
  let orig_bty = binding.bty in
  let bty = Option.map (ops.ty st depth subst) binding.bty in
  let binding = { binding with Ast.bty } in
  match binding.binit with
  | None -> (binding, [])
  | Some init -> (
      (* const IntList = List(i32): a type binding, not a value. *)
      match init.edesc with
      | Ast.Expr_call (callee, args) -> (
          match template_of_callee st callee with
          | Some t when t.tret_type -> (
              match binding.bpattern.pat_desc with
              | Ast.Pat_name name_id -> (
                  match ops.type_args st depth subst t args init.espan with
                  | Some targs ->
                      let ty =
                        ops.instantiate_type st depth t targs init.espan
                      in
                      st.aliases <- (name_id.name, ty) :: st.aliases;
                      ( {
                          binding with
                          Ast.bty = Some ty;
                          binit =
                            Some
                              {
                                Ast.edesc = Ast.Expr_type ty;
                                espan = init.espan;
                              };
                        },
                        [] )
                  | None -> (binding, []))
              | _ ->
                  error st span
                    "a type function result must be bound to one name, for \
                     example `const IntList = List(i32)`";
                  (binding, []))
          | _ ->
              transform_value_binding ops st depth subst locals binding orig_bty
                init)
      | _ ->
          transform_value_binding ops st depth subst locals binding orig_bty
            init)

and transform_value_binding ops st depth subst locals (binding : Ast.binding)
    (orig_bty : Ast.ty option) (init : Ast.expr) : Ast.binding * Ast.stmt list =
  let is_const =
    match binding.bkind with
    | Ast.Bind_const | Ast.Bind_comptime_const -> true
    | Ast.Bind_var -> false
  in
  if not is_const then
    ( {
        binding with
        Ast.binit = Some (ops.expr_expected st depth subst locals orig_bty init);
      },
      [] )
  else
    (* Try compile-time evaluation of the call so aggregates, strings,
       arrays, and structs materialize as literal values runtime code
       can read, with static backing for slices and strings. *)
    let generated_before = st.generated in
    let cache_before = st.cache in
    let transformed = ops.expr_expected st depth subst locals orig_bty init in
    let drop_new_instantiation () =
      (* A materialized compile-time call needs no runtime function:
         dropping it also drops escape checks that only apply to
         runtime returns, such as a slice field with static backing. *)
      match transformed.edesc with
      | Ast.Expr_call ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, _)
        when String.contains id.name '$'
             && not
                  (List.exists
                     (fun (item : Ast.item) ->
                       match item.idesc with
                       | Ast.Item_fn f -> f.fname.name = id.name
                       | _ -> false)
                     generated_before) ->
          st.generated <-
            List.filter
              (fun (item : Ast.item) ->
                match item.idesc with
                | Ast.Item_fn f -> f.fname.name <> id.name
                | _ -> true)
              st.generated;
          st.fn_decls <-
            List.filter (fun (name, _, _) -> name <> id.name) st.fn_decls;
          st.cache <-
            List.filter (fun (_, name) -> name <> id.name) cache_before
            @ List.filter
                (fun (key, name) ->
                  name <> id.name && not (List.mem_assoc key cache_before))
                st.cache
      | _ -> ()
    in
    let ret_ty =
      match init.edesc with
      | Ast.Expr_call (callee, args) -> (
          match template_of_callee st callee with
          | Some t -> (
              match ops.type_args st depth subst t args init.espan with
              | Some targs ->
                  let subst2 =
                    List.map2
                      (fun (pname, _) arg -> (pname, arg))
                      t.ttype_params targs
                  in
                  let saved = st.env in
                  st.env <- Some t;
                  let result = Option.map (ops.ty st depth subst2) t.tsig.ret in
                  st.env <- saved;
                  result
              | None -> None)
          | None -> (
              match callee.edesc with
              | Ast.Expr_name [ id ] ->
                  List.find_map
                    (fun (name, sig_, _) ->
                      if name = id.name then sig_.Ast.ret else None)
                    st.fn_decls
              | _ -> None))
      | _ -> None
    in
    let generic_call =
      match init.edesc with
      | Ast.Expr_call (callee, _) -> template_of_callee st callee <> None
      | _ -> false
    in
    match ret_ty with
    | Some ty
      when generic_call && ty_has_pointer ty
           && (binding.bkind = Ast.Bind_comptime_const || locals = []) ->
        error st init.espan
          "a compile-time value cannot contain a pointer: the pointer would \
           point into compile-time memory that does not exist at runtime. \
           Return the value itself, a slice, or a string instead";
        ( {
            binding with
            Ast.binit =
              Some { Ast.edesc = Ast.Expr_unreachable; espan = init.espan };
          },
          [] )
    | Some ty when not (is_materializable_ret st ty) ->
        ({ binding with Ast.binit = Some transformed }, [])
    | None -> ({ binding with Ast.binit = Some transformed }, [])
    | Some ty -> (
        match
          Typeck_comptime.eval_result ~consts:st.consts ~fns:st.fn_decls
            ~layout:(ops.layout st) ~offset:st.offset ~type_pred:st.type_pred
            ~type_eq:(ast_type_eq st) transformed
        with
        | Ok value ->
            if value_nodes value > max_value_nodes then (
              error st init.espan
                ("this compile-time value is too large to materialize (over "
                ^ string_of_int max_value_nodes
                ^ " elements and characters). Build it at runtime instead, or \
                   split it into smaller constants");
              ( {
                  binding with
                  Ast.binit =
                    Some
                      { Ast.edesc = Ast.Expr_unreachable; espan = init.espan };
                },
                [] ))
            else (
              drop_new_instantiation ();
              ( {
                  binding with
                  (* Keep the call's return type on the binding: a
                     materialized list literal alone would re-infer as
                     an array and lose tuple/optional member types. *)
                  Ast.bty =
                    (match binding.Ast.bty with
                    | Some _ as t -> t
                    | None -> Some ty);
                  Ast.binit = Some (expr_of_value st init.espan (Some ty) value);
                },
                [] ))
        | Error _ ->
            (* Not compile-time evaluable: a plain const keeps the
               runtime call; a comptime const is diagnosed by the
               checker with the runtime-value message. *)
            ({ binding with Ast.binit = Some transformed }, []))

and transform_item ops st depth subst (item : Ast.item) : Ast.item =
  let mk desc = { item with Ast.idesc = desc } in
  match item.idesc with
  | Ast.Item_fn f ->
      let sig_ = ops.sig_ st depth subst f.fsig in
      let locals =
        List.filter_map
          (fun (p : Ast.param) ->
            match (p.pdesc, p.pty) with
            | Ast.Param_name id, Some ty -> Some (id.name, ty)
            | _ -> None)
          sig_.params
      in
      let saved_ret = st.ret_ty in
      st.ret_ty <- sig_.Ast.ret;
      let fbody =
        Option.map (transform_block ops st depth subst locals) f.fbody
      in
      st.ret_ty <- saved_ret;
      mk (Ast.Item_fn { f with fsig = sig_; fbody })
  | Ast.Item_struct s ->
      mk
        (Ast.Item_struct
           { s with sfields = List.map (ops.field st depth subst) s.sfields })
  | Ast.Item_enum e ->
      mk
        (Ast.Item_enum
           {
             e with
             ebacking = Option.map (ops.ty st depth subst) e.ebacking;
             evariants =
               List.map
                 (fun (v : Ast.variant) ->
                   {
                     v with
                     Ast.vpayload =
                       List.map (ops.field st depth subst) v.vpayload;
                     vdiscriminant =
                       Option.map (ops.expr st depth subst []) v.vdiscriminant;
                   })
                 e.evariants;
           })
  | Ast.Item_type_alias a ->
      let tty = ops.ty st depth subst a.tty in
      st.aliases <- (a.tname.name, tty) :: st.aliases;
      mk (Ast.Item_type_alias { a with tty })
  | Ast.Item_binding binding -> (
      match type_binding_item ops st depth subst binding item.ispan with
      | Some alias_item -> alias_item
      | None ->
          let binding, _ =
            transform_binding ops st depth subst [] binding item.ispan
          in
          mk (Ast.Item_binding binding))
  | Ast.Item_test t ->
      mk
        (Ast.Item_test
           {
             t with
             test_body = transform_block ops st depth subst [] t.test_body;
           })
  | Ast.Item_comptime (vis, e) ->
      mk (Ast.Item_comptime (vis, ops.expr st depth subst [] e))
  | Ast.Item_invalid -> item
