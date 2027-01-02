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
      (* Methods reject rest parameters outright in the method
         checker; validating position here too would double-report. *)
      if f.fowner = None then validate_rest_params ctx f.fsig.params;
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
                excluded_variants = [];
                in_fn_body = true;
                allowed_warnings =
                  List.concat_map
                    (fun (attr : Ast.attribute) ->
                      if attr.aname.name = "allow" then
                        List.map fst (Typeck_attrs.attr_name_args attr)
                      else [])
                    item.iattrs;
                current_item =
                  Ast.fn_symbol_name f.fowner f.fowner_binders f.fname;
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
                      | Hir.Ty_slice _ | Hir.Ty_array _ | Hir.Ty_vec _
                      | Hir.Ty_tuple _ | Hir.Ty_range _ | Hir.Ty_record _
                      | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _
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
             fname = Ast.fn_symbol_name f.fowner f.fowner_binders f.fname;
             fvis = Typeck_decls.visibility f.fvis;
             fparams = List.rev !hparams_ref;
             fret = ret;
             fvariadic = variadic;
             fextern = f.fextern;
             funsafe = f.funsafe;
             flink_libs = Typeck_attrs.link_libs_of_attrs item.iattrs;
             finline = Typeck_attrs.inline_of_attrs item.iattrs;
             fcold = Typeck_attrs.cold_of_attrs item.iattrs;
             fdeprecated = Typeck_attrs.deprecated_of_attrs item.iattrs;
             fguard = Typeck_attrs.guard_of_attrs ctx f.fsig item.iattrs;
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
             ssynchronized =
               List.exists
                 (fun (a : Ast.attribute) -> a.aname.name = "synchronized")
                 item.iattrs;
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
