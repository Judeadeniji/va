open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

let visibility = function
  | Ast.Private -> Hir.Private
  | Ast.Pub -> Hir.Pub
  | Ast.Pub_package -> Hir.Pub_package

let collect_decls ctx (file : Ast.file) : decls =
  let structs = ref [] in
  let enums = ref [] in
  let aliases = ref [] in
  let seen = ref [] in
  let declare name span =
    if List.mem name !seen then
      error ctx "E0201" span ("duplicate declaration of `" ^ name ^ "`")
    else seen := name :: !seen
  in
  (* First pass: names only, so field types can reference later decls. *)
  List.iter
    (fun (item : Ast.item) ->
      match item.idesc with
      | Ast.Item_struct s ->
          declare s.sname.name s.sname.nspan;
          structs := (s.sname.name, [], visibility s.svis) :: !structs
      | Ast.Item_enum e ->
          declare e.ename.name e.ename.nspan;
          enums := (e.ename.name, e.eerror, [], visibility e.evis) :: !enums
      | Ast.Item_type_alias a ->
          declare a.tname.name a.tname.nspan;
          aliases := (a.tname.name, a.tty) :: !aliases
      | Ast.Item_fn f -> declare f.fname.name f.fname.nspan
      | Ast.Item_binding b -> (
          match b.bpattern.pat_desc with
          | Ast.Pat_name id -> declare id.name id.nspan
          | _ -> ())
      | Ast.Item_test _ | Ast.Item_comptime _ | Ast.Item_invalid -> ())
    file.fitems;
  let ctx0 =
    {
      ctx with
      decls = { structs = !structs; enums = !enums; aliases = !aliases };
    }
  in
  (* Second pass: resolve fields/variants with all names in scope. *)
  let structs =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_struct s ->
            Some
              ( s.sname.name,
                List.map (T.resolve_field ctx0) s.sfields,
                visibility s.svis )
        | _ -> None)
      file.fitems
  in
  let enums =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_enum e ->
            let variants =
              List.map
                (fun (v : Ast.variant) ->
                  {
                    Hir.vname = v.vname.name;
                    vpayload = List.map (T.resolve_field ctx0) v.vpayload;
                    vdiscriminant = None;
                    vspan = v.vspan;
                  })
                e.evariants
            in
            Some (e.ename.name, e.eerror, variants, visibility e.evis)
        | _ -> None)
      file.fitems
  in
  { structs; enums; aliases = !aliases }

let fn_symbol ctx (item : Ast.item) =
  match item.idesc with
  | Ast.Item_fn f ->
      let fn_ty = T.fn_ty_of_sig ctx f.fsig in
      Some
        {
          Name_res.sname = f.fname.name;
          sty = Hir.Ty_fn fn_ty;
          smutable = false;
          skind =
            (if f.fextern <> None then Name_res.Extern_fn
             else Name_res.Module_fn);
          svis = visibility f.fvis;
          sspan = f.fname.nspan;
        }
  | _ -> None

let module_env checker ctx (file : Ast.file) =
  (* Symbol types are resolved again when items are checked; use a scratch
     diagnostic sink here so each error is reported once. *)
  let ctx = { ctx with diags = ref [] } in
  let symbols = ref [] in
  List.iter
    (fun (item : Ast.item) ->
      match item.idesc with
      | Ast.Item_fn _ -> (
          match fn_symbol ctx item with
          | Some sym -> symbols := sym :: !symbols
          | None -> ())
      | Ast.Item_binding b -> (
          match b.bpattern.pat_desc with
          | Ast.Pat_name id ->
              let ty =
                match b.bty with
                | Some t -> T.resolve_ty ctx t
                | None -> (
                    match b.binit with
                    | Some init -> (
                        match init.edesc with
                        | Ast.Expr_intrinsic
                            ( { Ast.name = "import"; _ },
                              [ { Ast.edesc = Ast.Expr_literal lit; _ } ] ) -> (
                            match
                              Typeck_fmt.decode_string_literal lit.ltext
                            with
                            | Some path -> Hir.Ty_module path
                            | None -> Hir.Ty_invalid)
                        | _ ->
                            let scratch =
                              { ctx with diags = ref []; unsafe_depth = 1 }
                            in
                            (checker.expr scratch
                               (Name_res.with_module (List.rev !symbols))
                               ~expected:None init)
                              .ety)
                    | None -> Hir.Ty_invalid)
              in
              symbols :=
                {
                  Name_res.sname = id.name;
                  sty = ty;
                  smutable = b.bkind = Ast.Bind_var;
                  skind =
                    (if
                       ty = Hir.Ty_module "builtin"
                       || match ty with Hir.Ty_module _ -> true | _ -> false
                     then Name_res.Import
                     else Name_res.Module_binding);
                  svis = visibility b.bvis;
                  sspan = id.nspan;
                }
                :: !symbols
          | _ -> ())
      | Ast.Item_struct _ | Ast.Item_enum _ | Ast.Item_type_alias _
      | Ast.Item_test _ | Ast.Item_comptime _ | Ast.Item_invalid ->
          ())
    file.fitems;
  Name_res.with_module (List.rev !symbols)

let check_item checker ctx env (item : Ast.item) : Hir.item =
  let span = item.ispan in
  let mk idesc = { Hir.idesc; ispan = span } in
  match item.idesc with
  | Ast.Item_fn f ->
      let hparams =
        List.filter_map
          (fun (p : Ast.param) ->
            match p.pdesc with
            | Ast.Param_variadic -> None
            | Ast.Param_name _ | Ast.Param_pattern _ ->
                Some (T.resolve_param ctx p))
          f.fsig.params
      in
      let variadic =
        List.exists
          (fun (p : Ast.param) -> p.pdesc = Ast.Param_variadic)
          f.fsig.params
      in
      if variadic && f.fextern = None then
        error ctx "E0302" span
          "bare `...` variadic is only allowed on extern declarations (D-FUN-5)";
      let rest_count =
        List.length (List.filter (fun p -> p.Hir.prest) hparams)
      in
      if rest_count > 1 then
        error ctx "E0302" span "at most one rest parameter (D-FUN-5)";
      let annotated_ret = Option.map (T.resolve_ty ctx) f.fsig.ret in
      let body_env =
        List.fold_left2
          (fun env (p : Ast.param) (hp : Hir.param) ->
            match p.pdesc with
            | Ast.Param_name id ->
                fst
                  (Name_res.define env
                     {
                       Name_res.sname = id.name;
                       sty = hp.Hir.pty;
                       smutable = false;
                       skind = Name_res.Param;
                       svis = Hir.Private;
                       sspan = id.nspan;
                     })
            | Ast.Param_pattern pat ->
                fst (checker.pattern ctx env hp.Hir.pty false pat)
            | Ast.Param_variadic -> env)
          (Name_res.push_scope env)
          (List.filter
             (fun (p : Ast.param) -> p.pdesc <> Ast.Param_variadic)
             f.fsig.params)
          hparams
      in
      let hbody, ret =
        match f.fbody with
        | None ->
            if f.fextern = None then
              error ctx "E0300" span "function without a body must be extern";
            (None, Option.value annotated_ret ~default:Hir.Ty_void)
        | Some body ->
            let ctx' =
              { ctx with ret_ty = annotated_ret; loops = []; narrowing = [] }
            in
            let hb = checker.block ctx' body_env ~expected:annotated_ret body in
            let ret =
              match annotated_ret with
              | Some t ->
                  if hb.Hir.bty <> Hir.Ty_void || t = Hir.Ty_void then
                    Typeck_expr.check_assignable ctx body.bspan hb.Hir.bty t
                      "function body";
                  t
              | None -> hb.Hir.bty
            in
            (Some hb, ret)
      in
      mk
        (Hir.Item_fn
           {
             fname = f.fname.name;
             fvis = visibility f.fvis;
             fparams = hparams;
             fret = ret;
             fvariadic = variadic;
             fextern = f.fextern;
             fbody = hbody;
           })
  | Ast.Item_struct s ->
      let fields =
        match T.struct_fields ctx [ s.sname.name ] with
        | Some fs -> fs
        | None -> List.map (T.resolve_field ctx) s.sfields
      in
      mk
        (Hir.Item_struct
           { sname = s.sname.name; svis = visibility s.svis; sfields = fields })
  | Ast.Item_enum e ->
      let variants =
        match T.enum_variants ctx [ e.ename.name ] with
        | Some (_, vs) ->
            List.map2
              (fun (v : Ast.variant) (hv : Hir.variant) ->
                let disc =
                  Option.map
                    (checker.expr ctx env ~expected:(Some (Hir.Ty_int Hir.I64)))
                    v.vdiscriminant
                in
                { hv with Hir.vdiscriminant = disc })
              e.evariants vs
        | None -> []
      in
      if e.eerror then
        List.iter
          (fun (v : Hir.variant) ->
            if v.Hir.vpayload <> [] then
              error ctx "E0300" v.Hir.vspan
                "error enum variants carry no payload (D-ERR-8)")
          variants;
      mk
        (Hir.Item_enum
           {
             ename = e.ename.name;
             evis = visibility e.evis;
             ebacking = Option.map (T.resolve_ty ctx) e.ebacking;
             eerror = e.eerror;
             evariants = variants;
           })
  | Ast.Item_type_alias a ->
      mk
        (Hir.Item_type_alias
           {
             tname = a.tname.name;
             tvis = visibility a.tvis;
             tty = T.resolve_ty ctx a.tty;
           })
  | Ast.Item_binding b ->
      let _, hitem = Typeck_stmt.check_binding checker ctx env b span in
      hitem
  | Ast.Item_test t ->
      let hb =
        checker.block
          { ctx with ret_ty = Some Hir.Ty_void; loops = [] }
          env ~expected:None t.test_body
      in
      mk
        (Hir.Item_test
           {
             test_name = t.test_name.ltext;
             test_bench = t.test_bench;
             test_body = hb;
           })
  | Ast.Item_comptime _ ->
      (* Non-builtin comptime-if at item level: kept as pruned marker;
         general comptime evaluation is not Phase 2 (D-MET-1). *)
      mk Hir.Item_pruned
  | Ast.Item_invalid -> mk Hir.Item_invalid

let lower_file checker ~target ~name (file : Ast.file) =
  let aliases = Builtin_prune.builtin_aliases file in
  let pruned = Builtin_prune.prune_file target file in
  let ctx0 =
    make_ctx ~target ~builtin_aliases:aliases
      { structs = []; enums = []; aliases = [] }
  in
  let decls = collect_decls ctx0 pruned in
  let ctx = { ctx0 with decls } in
  let env = module_env checker ctx pruned in
  (* Module binding types inferred from initializers need a second pass
     once items are checked; check items in order with module env. *)
  let items = List.map (check_item checker ctx env) pruned.fitems in
  if has_errors ctx then Error (diagnostics ctx)
  else Ok { Hir.mname = name; mitems = items }
