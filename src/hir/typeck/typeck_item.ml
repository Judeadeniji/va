open Typeck_state

let collect_decls = Typeck_decls.collect_decls
let module_env = Typeck_decls.module_env

module Ast = Va_syntax.Ast
module T = Typeck_types

let check_item checker ctx env (item : Ast.item) : Hir.item =
  let span = item.ispan in
  let mk idesc = { Hir.idesc; ispan = span } in
  (match item.idesc with
  | Ast.Item_fn _ ->
      Typeck_attrs.validate_attributes ctx ~position:"fn" item.iattrs
  | Ast.Item_struct s ->
      Typeck_attrs.validate_attributes ctx ~position:"struct" item.iattrs;
      let layout = Typeck_attrs.layout_of_attrs item.iattrs in
      if layout.Hir.lpacked && layout.Hir.lc then
        error ctx "E0300" span "#[packed] and #[c] layouts conflict";
      List.iter
        (fun (f : Ast.field) ->
          Typeck_attrs.validate_attributes ctx ~position:"field" f.fattrs)
        s.sfields
  | Ast.Item_enum e ->
      Typeck_attrs.validate_attributes ctx ~position:"enum" item.iattrs;
      List.iter
        (fun (v : Ast.variant) ->
          Typeck_attrs.validate_attributes ctx ~position:"variant" v.vattrs;
          List.iter
            (fun (f : Ast.field) ->
              Typeck_attrs.validate_attributes ctx ~position:"field" f.fattrs)
            v.vpayload)
        e.evariants
  | Ast.Item_type_alias _ ->
      Typeck_attrs.validate_attributes ctx ~position:"type alias" item.iattrs
  | Ast.Item_binding _ ->
      Typeck_attrs.validate_attributes ctx ~position:"binding" item.iattrs
  | Ast.Item_test _ ->
      Typeck_attrs.validate_attributes ctx ~position:"test" item.iattrs
  | Ast.Item_comptime _ | Ast.Item_invalid ->
      Typeck_attrs.validate_attributes ctx ~position:"item" item.iattrs);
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
          "bare `...` variadic is only allowed on extern declarations";
      let rest_count =
        List.length (List.filter (fun p -> p.Hir.prest) hparams)
      in
      if rest_count > 1 then error ctx "E0302" span "at most one rest parameter";
      let annotated_ret = Option.map (T.resolve_ty ctx) f.fsig.ret in
      let hparams_ref = ref [] in
      let body_env =
        List.fold_left2
          (fun env (p : Ast.param) (hp : Hir.param) ->
            match p.pdesc with
            | Ast.Param_name id ->
                check_import_shadow ctx id.name id.nspan;
                hparams_ref := hp :: !hparams_ref;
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
                let env', hpat = checker.pattern ctx env hp.Hir.pty false pat in
                hparams_ref :=
                  { hp with Hir.ppattern = Some hpat } :: !hparams_ref;
                env'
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
              {
                ctx with
                ret_ty = annotated_ret;
                loops = [];
                narrowing = [];
                in_fn_body = true;
                allowed_warnings =
                  List.filter_map
                    (fun (attr : Ast.attribute) ->
                      if attr.aname.name = "allow" then
                        Typeck_attrs.attr_name_arg attr
                      else None)
                    item.iattrs;
                current_comptime_params =
                  List.filter_map
                    (fun (p : Ast.param) ->
                      match (p.pcomptime, p.pdesc) with
                      | true, Ast.Param_name id -> Some id.name
                      | _ -> None)
                    f.fsig.params;
              }
            in
            let hb = checker.block ctx' body_env ~expected:annotated_ret body in
            let ret =
              match annotated_ret with
              | Some t ->
                  Typeck_expr.check_assignable ctx body.bspan hb.Hir.bty t
                    "function body";
                  t
              | None -> hb.Hir.bty
            in
            (Some hb, ret)
      in
      Typeck_attrs.validate_extern ctx span item f.fextern
        (List.map (fun (p : Hir.param) -> p.Hir.pty) hparams)
        ret;
      (* D-RUN-1: exactly three main signatures. *)
      (if f.fname.name = "main" then
         let ret_ok =
           match ret with
           | Hir.Ty_void | Hir.Ty_int Hir.I32 -> true
           | Hir.Ty_error_union (Hir.Ty_void, _) -> true
           | _ -> false
         in
         if hparams <> [] || variadic || not ret_ok then
           error ctx "E0300" span
             "`main` must take no arguments and return nothing, `i32`, or \
              `void | error`. For example: `fn main(): i32 { 0 }`");
      mk
        (Hir.Item_fn
           {
             fname = f.fname.name;
             fvis = Typeck_decls.visibility f.fvis;
             fparams = List.rev !hparams_ref;
             fret = ret;
             fvariadic = variadic;
             fextern = f.fextern;
             flink_libs = Typeck_attrs.link_libs_of_attrs item.iattrs;
             finline = Typeck_attrs.inline_of_attrs item.iattrs;
             fcold = Typeck_attrs.cold_of_attrs item.iattrs;
             fdeprecated = Typeck_attrs.deprecated_of_attrs item.iattrs;
             fbody = hbody;
           })
  | Ast.Item_struct s ->
      let seen = ref [] in
      List.iter
        (fun (f : Ast.field) ->
          if List.mem f.fname.name !seen then
            error ctx "E0201" f.fname.nspan
              ("duplicate field `" ^ f.fname.name ^ "` in struct `"
             ^ s.sname.name ^ "`")
          else seen := f.fname.name :: !seen)
        s.sfields;
      let fields =
        match T.struct_fields ctx [ s.sname.name ] with
        | Some fs -> fs
        | None -> List.map (T.resolve_field ctx) s.sfields
      in
      mk
        (Hir.Item_struct
           {
             sname = s.sname.name;
             svis = Typeck_decls.visibility s.svis;
             sfields = fields;
             slayout = Typeck_attrs.layout_of_attrs item.iattrs;
           })
  | Ast.Item_enum e ->
      let seen = ref [] in
      List.iter
        (fun (v : Ast.variant) ->
          if List.mem v.vname.name !seen then
            error ctx "E0201" v.vname.nspan
              ("duplicate variant `" ^ v.vname.name ^ "` in enum `"
             ^ e.ename.name ^ "`")
          else seen := v.vname.name :: !seen)
        e.evariants;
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
                "error enum variants carry no payload")
          variants;
      mk
        (Hir.Item_enum
           {
             ename = e.ename.name;
             evis = Typeck_decls.visibility e.evis;
             ebacking = Option.map (T.resolve_ty ctx) e.ebacking;
             eerror = e.eerror;
             evariants = variants;
           })
  | Ast.Item_type_alias a ->
      mk
        (Hir.Item_type_alias
           {
             tname = a.tname.name;
             tvis = Typeck_decls.visibility a.tvis;
             tty = T.resolve_ty ctx a.tty;
           })
  | Ast.Item_binding b ->
      let _, hitem = Typeck_stmt.check_binding checker ctx env b span in
      hitem
  | Ast.Item_test t ->
      if not ctx.include_tests then mk Hir.Item_pruned
      else
        let hb =
          checker.block
            {
              ctx with
              ret_ty = Some Hir.Ty_void;
              loops = [];
              in_fn_body = true;
            }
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

let lower_file checker ~target ~name ?(user_modules = [])
    ?(imported_structs = []) ?(imported_enums = []) ?(imported_aliases = [])
    (file : Ast.file) =
  let aliases = Builtin_prune.builtin_aliases file in
  let pruned = Builtin_prune.prune_file target file in
  let ctx0 =
    make_ctx ~target ~builtin_aliases:aliases ~user_modules
      { structs = []; enums = []; aliases = [] }
  in
  (* D-MET-1: collect comptime fns and evaluate comptime consts in order. *)
  let comptime_fns =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_fn { fname; fsig; fbody = Some body; _ } ->
            Some (fname.name, fsig, body)
        | _ -> None)
      pruned.fitems
  in
  let comptime_consts =
    List.fold_left
      (fun acc (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_binding
            {
              bkind = Ast.Bind_comptime_const;
              bpattern = { Ast.pat_desc = Ast.Pat_name id; _ };
              binit = Some init;
              _;
            } -> (
            match Typeck_comptime.eval ~consts:acc ~fns:comptime_fns init with
            | Some v -> (id.name, v) :: acc
            | None ->
                error ctx0 "E0318" item.ispan
                  "comptime const initializer is not compile-time evaluable";
                acc)
        | _ -> acc)
      [] pruned.fitems
  in
  (* Item-level comptime-if over user constants (comptime const or plain
     const with evaluable initializer), splicing the taken branch's
     declarations before decl collection. *)
  let if_consts =
    List.fold_left
      (fun acc (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_binding
            {
              bkind = Ast.Bind_const;
              bpattern = { Ast.pat_desc = Ast.Pat_name id; _ };
              binit = Some init;
              _;
            } -> (
            match
              Typeck_comptime.eval ~consts:(acc @ comptime_consts)
                ~fns:comptime_fns init
            with
            | Some v -> (id.name, v) :: acc
            | None -> acc)
        | _ -> acc)
      [] pruned.fitems
    @ comptime_consts
  in
  let pruned =
    let rec splice_item (item : Ast.item) : Ast.item list =
      match item.idesc with
      | Ast.Item_comptime { Ast.edesc = Ast.Expr_if ife; _ } -> (
          match
            Typeck_comptime.eval ~consts:if_consts ~fns:comptime_fns ife.if_cond
          with
          | Some (Typeck_comptime.VBool true) -> decls_of_block ife.if_then
          | Some (Typeck_comptime.VBool false) -> (
              match ife.if_else with
              | None -> []
              | Some (Ast.Else_block b) -> decls_of_block b
              | Some (Ast.Else_if x) ->
                  splice_item { item with Ast.idesc = Ast.Item_comptime x })
          | _ ->
              error ctx0 "E0318" item.ispan
                "item-level comptime-if condition is not compile-time evaluable";
              [])
      | _ -> [ item ]
    and decls_of_block (b : Ast.block) =
      List.concat_map
        (fun (s : Ast.stmt) ->
          match s.sdesc with Ast.Stmt_decl item -> splice_item item | _ -> [])
        b.bstmts
    in
    { pruned with Ast.fitems = List.concat_map splice_item pruned.fitems }
  in
  let decls = Typeck_decls.collect_decls ctx0 pruned in
  let comptime_params =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_fn { fname; fsig; _ } ->
            let names =
              List.filter_map
                (fun (param : Ast.param) ->
                  match (param.pcomptime, param.pdesc) with
                  | true, Ast.Param_name id -> Some id.name
                  | _ -> None)
                fsig.params
            in
            if names = [] then None else Some (fname.name, names)
        | _ -> None)
      pruned.fitems
  in
  let import_aliases =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_binding
            {
              bpattern = { Ast.pat_desc = Ast.Pat_name id; _ };
              binit =
                Some
                  {
                    Ast.edesc =
                      Ast.Expr_intrinsic
                        ( { Ast.name = "import"; _ },
                          [ { Ast.edesc = Ast.Expr_literal lit; _ } ] );
                    _;
                  };
              _;
            } -> (
            match Typeck_fmt.decode_string_literal lit.ltext with
            | Some path -> Some (id.name, path)
            | None -> None)
        | _ -> None)
      pruned.fitems
  in
  let ctx =
    {
      ctx0 with
      decls;
      comptime_consts;
      comptime_fns;
      comptime_params;
      imported_structs;
      imported_enums;
      imported_aliases;
      import_aliases;
    }
  in
  (* Uniform return inference for all functions, private or public
     (user ruling 2026-12-28): fixpoint over unannotated bodies so mutual
     recursion resolves; explicit annotation still checked in check_item. *)
  let ctx =
    let rec iterate ctx rounds =
      if rounds <= 0 then ctx
      else
        let ctx =
          {
            ctx with
            deprecated =
              List.filter_map
                (fun (item : Ast.item) ->
                  match item.idesc with
                  | Ast.Item_fn f -> (
                      match Typeck_attrs.deprecated_of_attrs item.iattrs with
                      | Some msg -> Some (f.fname.name, msg)
                      | None -> None)
                  | _ -> None)
                pruned.fitems;
          }
        in
        let env = Typeck_decls.module_env checker ctx pruned in
        let inferred =
          List.filter_map
            (fun (item : Ast.item) ->
              match item.idesc with
              | Ast.Item_fn
                  { fname; fsig = { ret = None; _ }; fbody = Some _; _ } -> (
                  let scratch = { ctx with diags = ref [] } in
                  let hitem = check_item checker scratch env item in
                  match hitem.Hir.idesc with
                  | Hir.Item_fn { fret; _ } -> Some (fname.name, fret)
                  | _ -> None)
              | _ -> None)
            pruned.fitems
        in
        if inferred = ctx.inferred_rets then ctx
        else iterate { ctx with inferred_rets = inferred } (rounds - 1)
    in
    iterate ctx 10
  in
  let ctx =
    {
      ctx with
      deprecated =
        List.filter_map
          (fun (item : Ast.item) ->
            match item.idesc with
            | Ast.Item_fn f -> (
                match Typeck_attrs.deprecated_of_attrs item.iattrs with
                | Some msg -> Some (f.fname.name, msg)
                | None -> None)
            | _ -> None)
          pruned.fitems;
    }
  in
  let env = Typeck_decls.module_env checker ctx pruned in
  (* Module binding types inferred from initializers need a second pass
     once items are checked; check items in order with module env. *)
  let items = List.map (check_item checker ctx env) pruned.fitems in
  if has_errors ctx then Error (diagnostics ctx)
  else Ok { Hir.mname = name; mitems = items; mwarnings = diagnostics ctx }
