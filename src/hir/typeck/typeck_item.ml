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
                       sdecl = Name_res.Decl_param;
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
            let param_names =
              List.concat_map
                (fun (p : Ast.param) ->
                  match p.pdesc with
                  | Ast.Param_name id -> [ id.name ]
                  | Ast.Param_pattern pat -> Typeck_stmt_const.pattern_names pat
                  | Ast.Param_variadic -> [])
                f.fsig.params
            in
            let ctx' =
              {
                (Typeck_stmt_const.shadow_comptime ctx param_names) with
                ret_ty = annotated_ret;
                returns = ref [];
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
            let hb = checker.block ctx' body_env ~expected:None body in
            let ret =
              Typeck_return.finish ctx
                ~name:("`" ^ f.fname.name ^ "`")
                ~span:f.fname.nspan ~annotated:annotated_ret
                ~returns:(List.rev !(ctx'.returns)) ~body:hb
            in
            (Some { hb with Hir.bty = Hir.Ty_void }, ret)
      in
      Typeck_attrs.validate_extern ctx span item f.fextern
        (List.map (fun (p : Hir.param) -> p.Hir.pty) hparams)
        ret;
      (* D-RUN-1: exactly three main signatures. *)
      (if f.fname.name = "main" then
         let known_named path =
           T.is_error_ty ctx (Hir.Ty_named path)
           || List.exists
                (fun (n, _, _) -> n = String.concat "." path)
                ctx.decls.structs
           || List.exists
                (fun (n, _, _, _) -> String.concat "." path = n)
                ctx.decls.enums
           || List.mem path [ [ "io"; "IoError" ]; [ "mem"; "AllocError" ] ]
           || List.exists
                (fun (key, _, _, _) -> key = String.concat "\x00" path)
                ctx.imported_enums
           || List.exists
                (fun (key, _) -> key = String.concat "\x00" path)
                ctx.imported_structs
         in
         let ret_ok =
           match ret with
           | Hir.Ty_void | Hir.Ty_int Hir.I32 -> true
           | Hir.Ty_error_union (Hir.Ty_void, _) -> true
           | Hir.Ty_union members ->
               (* void | <error type>, including a name that already drew
                  an unknown-type diagnostic: do not cascade a second
                  main-signature error on top of it. *)
               List.mem Hir.Ty_void members
               && List.for_all
                    (function
                      | Hir.Ty_void | Hir.Ty_error | Hir.Ty_invalid -> true
                      | Hir.Ty_named path ->
                          T.is_error_ty ctx (Hir.Ty_named path)
                          || not (known_named path)
                      | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _
                      | Hir.Ty_float _ | Hir.Ty_char | Hir.Ty_str
                      | Hir.Ty_optional _ | Hir.Ty_pointer _
                      | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
                      | Hir.Ty_slice _ | Hir.Ty_array _ | Hir.Ty_tuple _
                      | Hir.Ty_range _ | Hir.Ty_record _ | Hir.Ty_fn _
                      | Hir.Ty_union _ | Hir.Ty_error_union _
                      | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null
                      | Hir.Ty_module _ | Hir.Ty_type ->
                          false)
                    members
           | Hir.Ty_invalid -> true
           | _ -> false
         in
         if hparams <> [] || variadic || not ret_ok then
           error ctx "E0300" span
             "`main` must take no arguments and return nothing, `i32`, or \
              `void | error` for an error type. For example: `fn main(): i32 { \
              return 0 }`");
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

let import_aliases_of (items : Ast.item list) =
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
    items

let comptime_fns_of (items : Ast.item list) =
  List.filter_map
    (fun (item : Ast.item) ->
      match item.idesc with
      | Ast.Item_fn { fname; fsig; fbody = Some body; _ } ->
          Some (fname.name, fsig, body)
      | _ -> None)
    items

(* Module-level destructuring ([const [a, b] = pair],
   [var Point { x, y } = p]) desugars into a private temporary holding
   the initializer (evaluated once) plus one ordinary module binding
   per destructured name, so module_env, exports, and MIR globals all
   see plain names. Refutable patterns are left alone for check_binding
   to diagnose. *)
let expand_module_destructuring (file : Ast.file) : Ast.file =
  let rec extractions (src : Ast.expr) (pat : Ast.pattern) :
      (Ast.ident * Ast.expr) list option =
    match pat.pat_desc with
    | Ast.Pat_wildcard -> Some []
    | Ast.Pat_name id -> Some [ (id, src) ]
    | Ast.Pat_tuple pats ->
        let parts =
          List.mapi
            (fun i (p : Ast.pattern) ->
              extractions
                {
                  Ast.edesc = Ast.Expr_tuple_index (src, string_of_int i);
                  espan = p.pat_span;
                }
                p)
            pats
        in
        if List.exists Option.is_none parts then None
        else Some (List.concat_map Option.get parts)
    | Ast.Pat_record (_, fields) ->
        let parts =
          List.map
            (fun (field, sub) ->
              let field_expr : Ast.expr =
                { Ast.edesc = Ast.Expr_field (src, field); espan = field.nspan }
              in
              match sub with
              | None -> Some [ (field, field_expr) ]
              | Some p -> extractions field_expr p)
            fields
        in
        if List.exists Option.is_none parts then None
        else Some (List.concat_map Option.get parts)
    | Ast.Pat_literal _ | Ast.Pat_range _ | Ast.Pat_path _ | Ast.Pat_invalid ->
        None
  in
  let expand_item (item : Ast.item) : Ast.item list =
    match item.idesc with
    | Ast.Item_binding
        ({ bpattern; binit = Some init; bkind; bty; bvis } as binding)
      when match bpattern.pat_desc with
           | Ast.Pat_tuple _ | Ast.Pat_record _ -> true
           | Ast.Pat_wildcard | Ast.Pat_name _ | Ast.Pat_literal _
           | Ast.Pat_range _ | Ast.Pat_path _ | Ast.Pat_invalid ->
               false -> (
        let temp : Ast.ident =
          {
            Ast.name =
              "destr$" ^ string_of_int bpattern.pat_span.Va_base.Span.start_off;
            nspan = bpattern.pat_span;
          }
        in
        let temp_expr : Ast.expr =
          { Ast.edesc = Ast.Expr_name [ temp ]; espan = bpattern.pat_span }
        in
        match extractions temp_expr bpattern with
        | None -> [ item ]
        | Some names ->
            let temp_kind =
              match bkind with
              | Ast.Bind_comptime_const -> Ast.Bind_comptime_const
              | Ast.Bind_const | Ast.Bind_var -> Ast.Bind_const
            in
            let temp_bty =
              match (bty, bpattern.pat_desc, init.Ast.edesc) with
              | None, Ast.Pat_tuple pats, Ast.Expr_list elems
                when List.length pats = List.length elems ->
                  let rec hole (pat : Ast.pattern) : Ast.ty =
                    {
                      Ast.tdesc =
                        (match pat.Ast.pat_desc with
                        | Ast.Pat_tuple sub -> Ast.Ty_tuple (List.map hole sub)
                        | Ast.Pat_wildcard | Ast.Pat_name _ | Ast.Pat_record _
                        | Ast.Pat_literal _ | Ast.Pat_range _ | Ast.Pat_path _
                        | Ast.Pat_invalid ->
                            Ast.Ty_invalid);
                      tspan = pat.Ast.pat_span;
                    }
                  in
                  Some
                    {
                      Ast.tdesc = Ast.Ty_tuple (List.map hole pats);
                      tspan = bpattern.pat_span;
                    }
              | _ -> bty
            in
            let temp_item : Ast.item =
              {
                item with
                Ast.idesc =
                  Ast.Item_binding
                    {
                      Ast.bkind = temp_kind;
                      bpattern =
                        {
                          Ast.pat_desc = Ast.Pat_name temp;
                          pat_span = bpattern.pat_span;
                        };
                      bty = temp_bty;
                      binit = Some init;
                      bvis = Ast.Private;
                    };
              }
            in
            let name_items =
              List.map
                (fun (id, expr) : Ast.item ->
                  {
                    Ast.idesc =
                      Ast.Item_binding
                        {
                          Ast.bkind;
                          bpattern =
                            {
                              Ast.pat_desc = Ast.Pat_name id;
                              pat_span = id.nspan;
                            };
                          bty = None;
                          binit = Some expr;
                          bvis;
                        };
                    ispan = id.nspan;
                    iattrs = [];
                    idocs = [];
                  })
                names
            in
            ignore binding;
            temp_item :: name_items)
    | Ast.Item_fn _ | Ast.Item_struct _ | Ast.Item_enum _
    | Ast.Item_type_alias _ | Ast.Item_binding _ | Ast.Item_test _
    | Ast.Item_comptime _ | Ast.Item_invalid ->
        [ item ]
  in
  { file with Ast.fitems = List.concat_map expand_item file.fitems }

let lower_file checker ~target ~name ?(user_modules = []) (file : Ast.file) =
  let aliases = Builtin_prune.builtin_aliases file in
  let pruned =
    expand_module_destructuring (Builtin_prune.prune_file target file)
  in
  let ctx0 =
    make_ctx ~target ~builtin_aliases:aliases
      { structs = []; enums = []; aliases = [] }
  in
  (* Qualify imported nominal types by defining module and seed
     cross-module comptime const values (["a.N"]). *)
  let import_aliases = import_aliases_of pruned.fitems in
  let imported =
    Typeck_module_meta.process_imports ~user_modules ~import_aliases
  in
  let local_layouts =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_struct st ->
            Some (st.sname.name, Typeck_attrs.layout_of_attrs item.iattrs)
        | _ -> None)
      pruned.fitems
  in
  let ctx_base =
    {
      ctx0 with
      user_modules = imported.user_modules;
      module_ids = imported.module_ids;
      same_package_modules = imported.same_package_modules;
      imported_structs = imported.imported_structs;
      imported_enums = imported.imported_enums;
      imported_aliases = imported.imported_aliases;
      import_aliases;
      struct_layouts = local_layouts @ imported.struct_layouts;
    }
  in
  let comptime_fns = comptime_fns_of pruned.fitems in
  (* Preliminary declarations (scratch diagnostics) so comptime consts can
     use @size_of/@align_of/@offset_of on local and imported types. *)
  let prelim_decls =
    Typeck_decls.collect_decls
      {
        ctx_base with
        diags = ref [];
        comptime_consts = imported.comptime_consts;
      }
      pruned
  in
  let consts1, widths1, _, _ =
    Typeck_stmt_const.eval_module_consts
      { ctx_base with decls = prelim_decls }
      comptime_fns imported.comptime_consts imported.comptime_widths
      pruned.fitems
  in
  (* Item-level comptime-if over user constants, splicing the taken
     branch's declarations before decl collection. *)
  let pruned =
    let rec splice_item (item : Ast.item) : Ast.item list =
      match item.idesc with
      | Ast.Item_comptime (_, { Ast.edesc = Ast.Expr_if ife; _ }) -> (
          let ctx =
            {
              ctx_base with
              decls = prelim_decls;
              comptime_consts = consts1;
              const_widths = widths1;
              comptime_fns;
            }
          in
          match Typeck_stmt_const.eval_const_init ctx ife.if_cond with
          | Ok (Typeck_comptime.VBool true) -> decls_of_block ife.if_then
          | Ok (Typeck_comptime.VBool false) -> (
              match ife.if_else with
              | None -> []
              | Some (Ast.Else_block b) -> decls_of_block b
              | Some (Ast.Else_if x) ->
                  splice_item
                    { item with Ast.idesc = Ast.Item_comptime (Ast.Private, x) }
              )
          | Ok _ | Error _ ->
              error ctx0 "E0318" item.ispan
                "item-level comptime-if condition is not compile-time \
                 evaluable: it must be a bool known at compile time";
              [])
      | _ -> [ item ]
    and decls_of_block (b : Ast.block) =
      List.concat_map
        (fun (s : Ast.stmt) ->
          match s.sdesc with Ast.Stmt_decl item -> splice_item item | _ -> [])
        b.bstmts
    in
    expand_module_destructuring
      { pruned with Ast.fitems = List.concat_map splice_item pruned.fitems }
  in
  let import_aliases = import_aliases_of pruned.fitems in
  let imported =
    Typeck_module_meta.process_imports ~user_modules ~import_aliases
  in
  let ctx_base =
    {
      ctx_base with
      user_modules = imported.user_modules;
      module_ids = imported.module_ids;
      same_package_modules = imported.same_package_modules;
      imported_structs = imported.imported_structs;
      imported_enums = imported.imported_enums;
      imported_aliases = imported.imported_aliases;
      import_aliases;
    }
  in
  let comptime_fns = comptime_fns_of pruned.fitems in
  let decls2 =
    Typeck_decls.collect_decls
      { ctx_base with diags = ref []; comptime_consts = consts1 }
      pruned
  in
  (* Final module const evaluation: forward references resolve, cycles and
     overflow are compile errors reported once here. *)
  let comptime_consts, const_widths, comptime_failed, const_errors =
    Typeck_stmt_const.eval_module_consts
      { ctx_base with decls = decls2 }
      comptime_fns imported.comptime_consts imported.comptime_widths
      pruned.fitems
  in
  List.iter (fun (span, msg) -> error ctx0 "E0318" span msg) const_errors;
  let decls =
    Typeck_decls.collect_decls
      { ctx_base with comptime_consts; const_widths }
      pruned
  in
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
  let ctx =
    {
      ctx_base with
      decls;
      comptime_consts;
      comptime_fns;
      comptime_params;
      comptime_failed;
      const_widths;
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
  let reexport_of alias =
    match List.assoc_opt alias import_aliases with
    | Some literal -> List.assoc_opt literal ctx.module_ids
    | None -> None
  in
  let mexports =
    Typeck_module_meta.exports_of_items ~reexport_of
      ~reexport_literal:(fun literal -> List.assoc_opt literal ctx.module_ids)
      items comptime_consts const_widths
  in
  if has_errors ctx then Error (diagnostics ctx)
  else
    Ok
      {
        Hir.mname = name;
        mitems = items;
        mexports;
        mwarnings = diagnostics ctx;
      }
