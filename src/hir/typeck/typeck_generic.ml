open Typeck_generic_state
module Ast = Va_syntax.Ast

type result = {
  file : Ast.file;
  diags : Va_base.Diagnostic.t list;
  instantiations : (string * string * Va_base.Span.t) list;
}

let rec ops : ops =
  {
    ty = (fun st d s t -> Typeck_generic_ty.transform_ty ops st d s t);
    field = (fun st d s f -> Typeck_generic_ty.transform_field ops st d s f);
    sig_ = (fun st d s g -> Typeck_generic_ty.transform_sig ops st d s g);
    pattern = (fun st d s p -> Typeck_generic_ty.transform_pattern ops st d s p);
    expr = (fun st d s l e -> Typeck_generic_expr.transform_expr ops st d s l e);
    expr_expected =
      (fun st d s l expected e ->
        Typeck_generic_expr.transform_expr_expected ops st d s l expected e);
    block =
      (fun st d s l b -> Typeck_generic_stmt.transform_block ops st d s l b);
    block_expected =
      (fun st d s l expected b ->
        Typeck_generic_stmt.transform_block_expected ops st d s l expected b);
    item = (fun st d s i -> Typeck_generic_stmt.transform_item ops st d s i);
    binding =
      (fun st d s l b span ->
        Typeck_generic_stmt.transform_binding ops st d s l b span);
    type_binding =
      (fun st d s b span ->
        Typeck_generic_stmt.type_binding_item ops st d s b span);
    instantiate_fn =
      (fun st d t args span ->
        Typeck_generic_inst.instantiate_fn ops st d t args span);
    instantiate_type =
      (fun st d t args span ->
        Typeck_generic_inst.instantiate_type ops st d t args span);
    type_args =
      (fun st d s t args span ->
        Typeck_generic_inst.type_args_of_call ops st d s t args span);
    value_args = Typeck_generic_inst.value_args_of_call;
    receiver_ty =
      (fun st subst locals recv ->
        Typeck_generic_expr.receiver_ty ops st subst locals recv);
    layout = (fun st ty -> Typeck_generic_inst.layout_of ops st ty);
    type_arg =
      (fun st d subst e -> Typeck_generic_inst.ty_of_type_arg ops st d subst e);
  }

let expand ~consts ~layout ~offset ~type_pred ~mem_gate ?(imported = [])
    ?(alias_paths = []) ?(decl_tys = []) ?(imported_fn_rets = [])
    ?(imported_field_tys = []) ?(imported_specs = []) ?(must_consume = [])
    ?current_module (file : Ast.file) : result =
  (* Local type aliases and re-export bindings, so the must-consume
     container gate can see through [const Src = backdrop.CancelSource]
     and [type Maybe = ?backdrop.CancelSource]. *)
  let decl_tys =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_type_alias a -> Some (a.tname.name, [ a.tty ])
        | Ast.Item_binding
            {
              bpattern = { Ast.pat_desc = Ast.Pat_name id; _ };
              binit = Some init;
              _;
            } -> (
            let path_of (e : Ast.expr) =
              let rec go (e : Ast.expr) =
                match e.edesc with
                | Ast.Expr_name path -> Some path
                | Ast.Expr_field (recv, field) ->
                    Option.map (fun p -> p @ [ field ]) (go recv)
                | _ -> None
              in
              go init
            in
            match init.edesc with
            | Ast.Expr_type ty -> Some (id.name, [ ty ])
            | Ast.Expr_name _ | Ast.Expr_field _ ->
                Option.map
                  (fun path ->
                    ( id.name,
                      [ { Ast.tdesc = Ast.Ty_name path; tspan = init.espan } ]
                    ))
                  (path_of init)
            | _ -> None)
        | _ -> None)
      file.fitems
    @ decl_tys
  in
  let templates =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_fn f when type_params_of f.fsig <> [] -> (
            match f.fbody with
            | Some body ->
                Some
                  {
                    tname = Ast.fn_symbol_name f.fowner f.fowner_binders f.fname;
                    tkey =
                      (match current_module with
                      | Some canonical ->
                          canonical ^ "\x00"
                          ^ Ast.fn_symbol_name f.fowner f.fowner_binders f.fname
                      | None -> f.fname.name);
                    tdisplay =
                      (match Ast.owner_base_name f.fowner with
                      | Some o -> o ^ "." ^ f.fname.name
                      | None -> f.fname.name);
                    tmodule = current_module;
                    tenv_members = [];
                    tenv_imports = [];
                    tvis = f.fvis;
                    titem = item;
                    tsig = f.fsig;
                    tbody = body;
                    ttype_params = type_params_of f.fsig;
                    towner = f.fowner;
                    tbinders = Ast.binder_names f.fowner_binders;
                    tret_type = ret_is_type f.fsig;
                  }
            | None -> None)
        | _ -> None)
      file.fitems
  in
  let imported_templates =
    List.fold_left
      (fun acc (_, t) ->
        if List.exists (fun u -> u.tkey = t.tkey) acc then acc else t :: acc)
      [] imported
  in
  if templates = [] && imported = [] then
    (* Still materialize const calls with only compile-time arguments
       when they return aggregates, so the boundary is uniform. *)
    let st =
      {
        templates = [];
        imported_paths = [];
        alias_paths;
        current_module;
        env = None;
        consts;
        layout;
        offset;
        type_pred;
        mem_gate;
        diags = [];
        generated = [];
        cache = [];
        structs =
          List.filter_map
            (fun (item : Ast.item) ->
              match item.idesc with
              | Ast.Item_struct s -> Some (s.sname.name, s.sfields)
              | _ -> None)
            file.fitems;
        struct_insts = [];
        aliases = [];
        fn_decls =
          List.filter_map
            (fun (item : Ast.item) ->
              match item.idesc with
              | Ast.Item_fn f -> (
                  match f.fbody with
                  | Some body ->
                      Some
                        ( Ast.fn_symbol_name f.fowner f.fowner_binders f.fname,
                          f.fsig,
                          body )
                  | None -> None)
              | _ -> None)
            file.fitems;
        instantiations = [];
        count = 0;
        capped = false;
        decl_tys;
        imported_fn_rets;
        imported_field_tys;
        imported_specs;
        span_stack = [];
        reported_formations = [];
        ret_ty = None;
        must_consume_decls = must_consume;
      }
    in
    let items = List.map (ops.item st 0 []) file.fitems in
    {
      file = { file with Ast.fitems = items };
      diags = List.rev st.diags;
      instantiations = [];
    }
  else
    let st =
      {
        templates = templates @ imported_templates;
        imported_paths = imported;
        alias_paths;
        current_module;
        env = None;
        consts;
        layout;
        offset;
        type_pred;
        mem_gate;
        diags = [];
        generated = [];
        cache = [];
        structs =
          List.filter_map
            (fun (item : Ast.item) ->
              match item.idesc with
              | Ast.Item_struct s -> Some (s.sname.name, s.sfields)
              | _ -> None)
            file.fitems;
        struct_insts = [];
        aliases = [];
        fn_decls =
          List.filter_map
            (fun (item : Ast.item) ->
              match item.idesc with
              | Ast.Item_fn f when type_params_of f.fsig = [] -> (
                  match f.fbody with
                  | Some body ->
                      Some
                        ( Ast.fn_symbol_name f.fowner f.fowner_binders f.fname,
                          f.fsig,
                          body )
                  | None -> None)
              | _ -> None)
            file.fitems;
        instantiations = [];
        count = 0;
        capped = false;
        decl_tys;
        imported_fn_rets;
        imported_field_tys;
        imported_specs;
        span_stack = [];
        reported_formations = [];
        ret_ty = None;
        must_consume_decls = must_consume;
      }
    in
    (* Validate templates: type parameters need a body, no extern, and
       a type-returning function may only take type parameters. *)
    List.iter
      (fun t ->
        match t.titem.idesc with
        | Ast.Item_fn f ->
            if f.fextern <> None then
              error st t.titem.ispan
                "an extern function cannot take a `T: type` parameter: extern \
                 functions have one concrete signature";
            if t.tret_type then
              List.iter
                (fun (p : Ast.param) ->
                  match (p.pdesc, p.pty) with
                  | Ast.Param_name id, Some ty
                    when (not (is_type_ty ty))
                         && not (f.fowner <> None && id.name = "self") ->
                      error st p.pspan
                        ("type function `" ^ t.tdisplay
                       ^ "` returns `type`, so parameter `" ^ id.name
                       ^ "` must also be a type parameter (`" ^ id.name
                       ^ ": type`): a type cannot depend on a runtime value")
                  | _ -> ())
                t.tsig.params
        | _ -> ())
      templates;
    let template_names = List.map (fun t -> t.tname) templates in
    let items =
      List.filter_map
        (fun (item : Ast.item) ->
          match item.idesc with
          | Ast.Item_fn f
            when List.mem
                   (Ast.fn_symbol_name f.fowner f.fowner_binders f.fname)
                   template_names ->
              None
          | _ -> Some (ops.item st 0 [] item))
        file.fitems
    in
    {
      file = { file with Ast.fitems = List.rev st.generated @ items };
      diags = List.rev st.diags;
      instantiations = st.instantiations;
    }
