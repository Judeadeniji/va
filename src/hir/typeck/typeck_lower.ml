open Typeck_state
module Ast = Va_syntax.Ast

let collect_decls = Typeck_decls.collect_decls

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
    | Ast.Pat_literal _ | Ast.Pat_range _ | Ast.Pat_path _ | Ast.Pat_type _
    | Ast.Pat_invalid ->
        None
  in
  let expand_item (item : Ast.item) : Ast.item list =
    match item.idesc with
    | Ast.Item_binding
        ({ bpattern; binit = Some init; bkind; bty; bvis } as binding)
      when match bpattern.pat_desc with
           | Ast.Pat_tuple _ | Ast.Pat_record _ -> true
           | Ast.Pat_wildcard | Ast.Pat_name _ | Ast.Pat_literal _
           | Ast.Pat_range _ | Ast.Pat_path _ | Ast.Pat_type _ | Ast.Pat_invalid
             ->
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
                        | Ast.Pat_type _ | Ast.Pat_invalid ->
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

let lower_file checker ~target ~name ?(user_modules = [])
    ?(include_tests = false) ?(imported_must_consume = []) (file : Ast.file) =
  let aliases = Builtin_prune.builtin_aliases file in
  let pruned =
    expand_module_destructuring (Builtin_prune.prune_file target file)
  in
  let ctx0 =
    {
      (make_ctx ~target ~builtin_aliases:aliases
         { structs = []; enums = []; aliases = [] })
      with
      module_name = name;
      include_tests;
      local_methods =
        List.filter_map
          (fun (item : Ast.item) ->
            match item.idesc with
            | Ast.Item_fn f when f.fowner <> None ->
                Some
                  ( Ast.fn_symbol_name f.fowner f.fowner_binders f.fname,
                    List.exists
                      (fun (param : Ast.param) ->
                        match param.pdesc with
                        | Ast.Param_name id -> id.name = "self"
                        | _ -> false)
                      f.fsig.params,
                    f.fvis )
            | _ -> None)
          pruned.fitems;
    }
  in
  (* Freestanding builds reject hosted imports/members in user code;
     stdlib modules themselves are exempt (their hosted members are
     rejected at the use site in user code). *)
  if
    (target.freestanding || target.os = Va_base.Target.Freestanding)
    && not (Typeck_types.is_stdlib_module name)
  then ctx0.diags := Freestanding_check.check pruned @ !(ctx0.diags);
  (* Qualify imported nominal types by defining module and seed
     cross-module comptime const values (["a.N"]). *)
  let import_aliases = import_aliases_of pruned.fitems in
  let imported =
    Typeck_module_meta.process_imports ~user_modules ~import_aliases
  in

  let local_reexports_of items imported import_aliases =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_binding
            {
              bkind = Ast.Bind_const | Ast.Bind_comptime_const;
              bpattern = { Ast.pat_desc = Ast.Pat_name id; _ };
              binit = Some init;
              _;
            } -> (
            let rec path_of (e : Ast.expr) =
              match e.Ast.edesc with
              | Ast.Expr_name path ->
                  Some (List.map (fun (i : Ast.ident) -> i.name) path)
              | Ast.Expr_field (recv, field) ->
                  Option.map (fun p -> p @ [ field.Ast.name ]) (path_of recv)
              | _ -> None
            in
            match path_of init with
            | None -> None
            | Some names -> (
                match
                  Typeck_module_meta.resolve_reexport_path_qualified
                    ~user_modules:imported.Typeck_module_meta.user_modules
                    ~import_aliases
                    ~module_ids:imported.Typeck_module_meta.module_ids names
                with
                | Some target ->
                    Some
                      {
                        lr_name = id.name;
                        lr_module = target.rt_module;
                        lr_target = target.rt_name;
                        lr_member = target.rt_member;
                      }
                | None -> None))
        | _ -> None)
      items
  in
  (* Local namespace aliases: [const heap = mem.heap] binds a name
     to a re-exported module, so types written through it
     ([heap.Gpa]) resolve to the defining module. *)
  let namespace_aliases_of items imported import_aliases =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_binding
            {
              bkind = Ast.Bind_const | Ast.Bind_comptime_const;
              bpattern = { Ast.pat_desc = Ast.Pat_name id; _ };
              binit = Some init;
              _;
            } -> (
            let rec path_of (e : Ast.expr) =
              match e.Ast.edesc with
              | Ast.Expr_name path ->
                  Some (List.map (fun (i : Ast.ident) -> i.name) path)
              | Ast.Expr_field (recv, field) ->
                  Option.map (fun p -> p @ [ field.Ast.name ]) (path_of recv)
              | _ -> None
            in
            match path_of init with
            | None -> None
            | Some names ->
                Option.map
                  (fun canonical -> (id.name, canonical))
                  (Typeck_module_meta.resolve_namespace_path_qualified
                     ~user_modules:imported.Typeck_module_meta.user_modules
                     ~import_aliases
                     ~module_ids:imported.Typeck_module_meta.module_ids names))
        | _ -> None)
      items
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
      synchronized_types = imported.synchronized_types;
      must_consume_decls =
        List.sort_uniq compare
          (Typeck_must_consume.join_handle_decl
           :: Typeck_must_consume.backdrop_surface_decls
          @ imported.must_consume_decls @ imported_must_consume);
      local_reexports = local_reexports_of pruned.fitems imported import_aliases;
      namespace_aliases =
        namespace_aliases_of pruned.fitems imported import_aliases;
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
  (* Top-level [if] over non-target compile-time conditions (constant
     flags, [builtin.optimize]): splice the taken branch's declarations
     before decl collection, and keep the dead branch's declarations
     to check below. Target-proven branches were already spliced by
     [Builtin_prune] without checking the dead side. *)
  let dead_top_items = ref [] in
  let pruned =
    let rec splice_item ~dead (item : Ast.item) : Ast.item list =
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
          let condition =
            match Builtin_prune.eval_full_condition target file ife.if_cond with
            | Some _ as known -> known
            | None -> (
                match Typeck_stmt_const.eval_const_init ctx ife.if_cond with
                | Ok (Typeck_comptime.VBool b) -> Some b
                | Ok _ | Error _ -> None)
          in
          let else_items ~dead =
            match ife.if_else with
            | None -> []
            | Some (Ast.Else_block b) -> decls_of_block ~dead b
            | Some (Ast.Else_if x) ->
                splice_item ~dead
                  { item with Ast.idesc = Ast.Item_comptime (Ast.Private, x) }
          in
          match condition with
          | Some true ->
              ignore (else_items ~dead:true);
              decls_of_block ~dead ife.if_then
          | Some false ->
              ignore (decls_of_block ~dead:true ife.if_then);
              else_items ~dead
          | None ->
              error ctx0 "E0318" item.ispan
                "a top-level `if` condition must be known at compile time, for \
                 example `if builtin.os == builtin.Os.linux` after `const \
                 builtin = @import(\"builtin\")`, or a constant flag";
              [])
      | _ ->
          if dead then (
            dead_top_items := item :: !dead_top_items;
            [])
          else [ item ]
    and decls_of_block ~dead (b : Ast.block) =
      List.concat_map
        (fun (s : Ast.stmt) ->
          match s.sdesc with
          | Ast.Stmt_decl item -> splice_item ~dead item
          | _ ->
              (* Only declarations may appear in a top-level [if];
                 anything else is rejected plainly instead of being
                 silently dropped. A target-proven dead branch is
                 skipped before this point, so it is not checked. *)
              error ctx0 "E0315" s.sspan
                "only declarations may appear inside a top-level `if`: a \
                 function, type, constant, or import. Move this statement into \
                 a function";
              [])
        b.bstmts
    in
    expand_module_destructuring
      {
        pruned with
        Ast.fitems = List.concat_map (splice_item ~dead:false) pruned.fitems;
      }
  in
  (* Method definitions: validate owner heads and desugar binders
     into leading type parameters before templates are collected. *)
  let pruned =
    let method_decls =
      Typeck_decls.collect_decls { ctx_base with diags = ref [] } pruned
    in
    let pruned, method_diags =
      Typeck_method.process ctx_base method_decls pruned
    in
    ctx0.diags := !(ctx0.diags) @ method_diags;
    pruned
  in
  (* Templates defined here are exported with their defining-module
     environment so importers can instantiate them; imported templates
     (direct, re-exported, private helpers) join the same expansion. *)
  let own_templates = pruned.fitems in
  (* Validate #[must_consume] before generic expansion removes type
     function declarations; the metadata travels with the module. *)
  let must_consume_decls =
    Typeck_must_consume.validate ctx_base own_templates
  in
  let own_template_env =
    let member_names =
      List.filter_map
        (fun (item : Ast.item) ->
          match item.idesc with
          | Ast.Item_fn f -> Some f.fname.name
          | Ast.Item_struct st -> Some st.sname.name
          | Ast.Item_enum e -> Some e.ename.name
          | Ast.Item_type_alias a -> Some a.tname.name
          | Ast.Item_binding b -> (
              match b.bpattern.pat_desc with
              | Ast.Pat_name id -> Some id.name
              | _ -> None)
          | Ast.Item_test _ | Ast.Item_comptime _ | Ast.Item_invalid -> None)
        pruned.fitems
    in
    {
      Hir.tenv_members = member_names;
      tenv_imports =
        List.filter_map
          (fun (alias, literal) ->
            Option.map
              (fun canonical -> (alias, canonical))
              (List.assoc_opt literal ctx_base.module_ids))
          import_aliases;
    }
  in
  let imported_template_paths, alias_paths =
    Typeck_module_meta.imported_templates ~user_modules ~import_aliases
  in
  let alias_paths =
    List.map
      (fun (name, canonical) -> ([ name ], canonical))
      ctx_base.namespace_aliases
    @ alias_paths
  in
  let imported_template_paths =
    List.filter_map
      (fun lr ->
        match lr.lr_member.Hir.mem_kind with
        | Hir.Member_template _ ->
            List.find_map
              (fun (_, tmpl) ->
                if
                  tmpl.Typeck_generic_state.tkey
                  = lr.lr_module ^ "\x00" ^ lr.lr_target
                then Some ([ lr.lr_name ], tmpl)
                else None)
              imported_template_paths
        | _ -> None)
      ctx_base.local_reexports
    @ imported_template_paths
  in
  (* Type functions: monomorphize templates and materialize compile-time
     aggregate values before declaration collection, so generated types
     and functions are ordinary declarations from here on. *)
  let generic =
    let layout_ctx =
      {
        ctx_base with
        must_consume_decls =
          Typeck_must_consume.join_handle_decl
          :: Typeck_must_consume.backdrop_surface_decls
          @ must_consume_decls @ imported.must_consume_decls;
        decls = prelim_decls;
        comptime_consts = consts1;
        const_widths = widths1;
        comptime_fns;
      }
    in
    (* Declared return and field types of imported declarations, so
       receiver inference sees through a binding inferred from an
       imported plain function ([fs.read_file(...)?]) or associated
       constructor ([collections.Bytes.init(alloc)]). *)
    let canonicals =
      List.map (fun (_, canonical, _, _) -> canonical) user_modules
      @ List.map fst ctx_base.user_modules
    in
    let imported_fn_rets =
      List.concat_map
        (fun (_, canonical, _same_package, members) ->
          List.filter_map
            (fun (m : Hir.member) ->
              match (m.Hir.mem_kind, m.Hir.mem_ty, m.Hir.mem_vis) with
              | Hir.Member_fn, Hir.Ty_fn fn_ty, Hir.Pub ->
                  Some
                    ( canonical,
                      m.Hir.mem_name,
                      Typeck_generic_imported.ast_of_hir_ty ~canonicals
                        fn_ty.Hir.ret )
              | _ -> None)
            members)
        user_modules
    in
    let imported_field_tys =
      List.concat_map
        (fun (key, fields) ->
          let module_id, struct_name =
            match String.split_on_char '\x00' key with
            | [ module_id; struct_name ] -> (module_id, struct_name)
            | _ -> ("", key)
          in
          List.map
            (fun (f : Hir.field) ->
              ( module_id,
                struct_name,
                f.Hir.fname,
                Typeck_generic_imported.ast_of_hir_ty ~canonicals f.Hir.fty ))
            fields)
        ctx_base.imported_structs
    in
    let imported_specs =
      List.concat_map
        (fun (_literal, canonical, same_package, members) ->
          List.filter_map
            (fun (m : Hir.member) ->
              match (m.mem_kind, m.mem_ty) with
              | Hir.Member_fn, Hir.Ty_fn fn_ty
                when (m.mem_vis = Hir.Pub || same_package)
                     && List.length (String.split_on_char '$' m.mem_name) >= 2
                ->
                  let params =
                    List.map
                      (fun (name, ty, rest) ->
                        {
                          Ast.pdesc =
                            (match name with
                            | Some n ->
                                Ast.Param_name
                                  { Ast.name = n; nspan = Va_base.Span.dummy }
                            | None -> Ast.Param_variadic);
                          pty = Some (Typeck_container_gate.ast_of_hir_ty ty);
                          pcomptime = false;
                          prest = rest;
                          pspan = Va_base.Span.dummy;
                        })
                      fn_ty.params
                  in
                  Some
                    ( canonical,
                      m.mem_name,
                      {
                        Ast.extern_linkage = None;
                        params;
                        ret =
                          Some (Typeck_container_gate.ast_of_hir_ty fn_ty.ret);
                        capture = None;
                      } )
              | _ -> None)
            members)
        user_modules
    in
    Typeck_generic.expand ~consts:consts1 ~imported_fn_rets ~imported_field_tys
      ~imported_specs
      ~layout:(Typeck_layout.layout_of_ast_ty layout_ctx)
      ~offset:(Typeck_layout.offset_of_ast_ty layout_ctx)
      ~type_pred:(Typeck_mem_gate.type_pred_of_ast layout_ctx)
      ~mem_gate:(Typeck_mem_gate.check_instantiation layout_ctx)
      ~imported:imported_template_paths ~alias_paths
      ~must_consume:
        (Typeck_must_consume.join_handle_decl
         :: Typeck_must_consume.backdrop_surface_decls
        @ must_consume_decls @ imported.must_consume_decls)
      ~decl_tys:
        (let of_hir tys = List.map Typeck_container_gate.ast_of_hir_ty tys in
         List.map
           (fun (name, fields, _) ->
             (name, of_hir (List.map (fun (f : Hir.field) -> f.Hir.fty) fields)))
           prelim_decls.structs
         @ List.map
             (fun (name, _, variants, _) ->
               ( name,
                 of_hir
                   (List.concat_map
                      (fun (v : Hir.variant) ->
                        List.map
                          (fun (f : Hir.field) -> f.Hir.fty)
                          v.Hir.vpayload)
                      variants) ))
             prelim_decls.enums
         @ List.map (fun (name, ty) -> (name, [ ty ])) prelim_decls.aliases
         @ List.concat_map
             (fun (canonical, members) ->
               List.filter_map
                 (fun (m : Hir.member) ->
                   match m.Hir.mem_kind with
                   | Hir.Member_reexport { target_module; target_name } ->
                       Some
                         ( canonical ^ "\x00" ^ m.Hir.mem_name,
                           of_hir
                             [ Hir.Ty_named [ target_module; target_name ] ] )
                   | _ -> None)
                 members)
             ctx_base.user_modules
         @ List.map
             (fun (name, fields) ->
               ( name,
                 of_hir (List.map (fun (f : Hir.field) -> f.Hir.fty) fields) ))
             ctx_base.imported_structs
         @ List.map
             (fun (name, _, variants, _) ->
               ( name,
                 of_hir
                   (List.concat_map
                      (fun (v : Hir.variant) ->
                        List.map
                          (fun (f : Hir.field) -> f.Hir.fty)
                          v.Hir.vpayload)
                      variants) ))
             ctx_base.imported_enums
         @ List.map
             (fun (name, ty, _) -> (name, of_hir [ ty ]))
             ctx_base.imported_aliases)
      ?current_module:(if name = "main" then None else Some name)
      pruned
  in
  let pruned = generic.Typeck_generic.file in
  ctx0.diags := !(ctx0.diags) @ generic.Typeck_generic.diags;
  let import_aliases_after = import_aliases_of pruned.fitems in
  (* Generic expansion rarely changes the import set; when it does
     not, the imported metadata computed above is still exact and
     recomputing it was half the import-processing cost. *)
  let imported, import_aliases =
    if import_aliases_after = import_aliases then (imported, import_aliases)
    else
      ( Typeck_module_meta.process_imports ~user_modules
          ~import_aliases:import_aliases_after,
        import_aliases_after )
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
      local_reexports = local_reexports_of pruned.fitems imported import_aliases;
      namespace_aliases =
        namespace_aliases_of pruned.fitems imported import_aliases;
      synchronized_types =
        imported.synchronized_types
        @ List.concat_map
            (fun (item : Ast.item) ->
              match item.idesc with
              | Ast.Item_struct st
                when List.exists
                       (fun (a : Ast.attribute) ->
                         a.aname.name = "synchronized")
                       item.iattrs ->
                  [ [ st.sname.name ]; [ name; st.sname.name ] ]
              | Ast.Item_fn _ | Ast.Item_struct _ | Ast.Item_enum _
              | Ast.Item_type_alias _ | Ast.Item_binding _ | Ast.Item_test _
              | Ast.Item_comptime _ | Ast.Item_invalid ->
                  [])
            pruned.fitems;
      must_consume_decls =
        List.sort_uniq compare
          (Typeck_must_consume.join_handle_decl
           :: Typeck_must_consume.backdrop_surface_decls
          @ must_consume_decls @ imported.must_consume_decls);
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
                  let hitem = Typeck_item.check_item checker scratch env item in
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
      guards =
        List.filter_map
          (fun (item : Ast.item) ->
            match item.idesc with
            | Ast.Item_fn f -> (
                match Typeck_attrs.guard_of_attrs ctx f.fsig item.iattrs with
                | Some (idx, ty) -> Some (f.fname.name, idx, ty)
                | None -> None)
            | _ -> None)
          pruned.fitems;
    }
  in
  let env = Typeck_decls.module_env checker ctx pruned in
  (* Module binding types inferred from initializers need a second pass
     once items are checked; check items in order with module env. *)
  let items =
    List.map
      (fun (item : Ast.item) ->
        let generated_name =
          match item.idesc with
          | Ast.Item_fn f -> Some f.fname.name
          | Ast.Item_struct s -> Some s.sname.name
          | _ -> None
        in
        let instantiation =
          match generated_name with
          | Some name ->
              List.find_opt
                (fun (n, _, _) -> n = name)
                generic.Typeck_generic.instantiations
          | None -> None
        in
        match instantiation with
        | None -> Typeck_item.check_item checker ctx env item
        | Some (_, display, call_span) ->
            let before = !(ctx.diags) in
            let checked = Typeck_item.check_item checker ctx env item in
            let fresh, old =
              List.partition (fun d -> not (List.memq d before)) !(ctx.diags)
            in
            ctx.diags :=
              old
              @ List.map
                  (fun (d : Va_base.Diagnostic.t) ->
                    if d.severity = Va_base.Diagnostic.Error then
                      {
                        d with
                        Va_base.Diagnostic.message =
                          d.message ^ " (in instantiation `" ^ display ^ "`)";
                        secondary =
                          d.secondary @ [ (call_span, "instantiated here") ];
                      }
                    else d)
                  fresh;
            checked)
      pruned.fitems
  in
  Typeck_sync_attr.validate ctx items;
  (* Check dead top-level declarations (constant-flag and optimize
     branches) as if enabled: errors count, warnings do not, and
     nothing is spliced into the module, exported, or compiled. *)
  (match !dead_top_items with
  | [] -> ()
  | dead_items ->
      let dead_items =
        (expand_module_destructuring
           { pruned with Ast.fitems = List.rev dead_items })
          .Ast.fitems
      in
      Typeck_dead.check checker ctx env pruned dead_items);
  let reexport_of alias =
    match List.assoc_opt alias import_aliases with
    | Some literal -> List.assoc_opt literal ctx.module_ids
    | None -> None
  in
  let mexports =
    Typeck_module_meta.exports_of_items ~reexport_of
      ~reexport_literal:(fun literal -> List.assoc_opt literal ctx.module_ids)
      ~user_modules ~import_aliases ~templates:own_templates
      ~must_consume:(must_consume_decls @ imported.must_consume_decls)
      ~template_env:own_template_env items comptime_consts const_widths
  in
  (* Single-item re-export cannot widen visibility: publishing a
     unmarked declaration requires the defining
     module to mark it [pub]. The re-export item itself creates no
     declaration, so it is pruned from the module after exports are
     computed; local uses were already resolved to the original. *)
  let items =
    List.map
      (fun (item : Hir.item) ->
        match item.Hir.idesc with
        | Hir.Item_binding { bkind; bpattern; binit = Some init; bvis; _ }
          when bkind <> Hir.Bind_var -> (
            match
              (bpattern.Hir.pdesc, Typeck_module_meta.path_of_hir_init init)
            with
            | Hir.Pat_name name, Some (_ :: _ :: _ as path) -> (
                match
                  Typeck_module_meta.resolve_reexport_path ~user_modules
                    ~import_aliases path
                with
                | Some target ->
                    if
                      bvis = Hir.Pub
                      && target.rt_member.Hir.mem_vis <> Hir.Pub
                      && not
                           (List.exists
                              (fun (d : Va_base.Diagnostic.t) ->
                                d.severity = Va_base.Diagnostic.Error
                                && d.span.Va_base.Span.start_off
                                   >= item.Hir.ispan.Va_base.Span.start_off
                                && d.span.Va_base.Span.start_off
                                   < item.Hir.ispan.Va_base.Span.end_off)
                              !(ctx.diags))
                    then
                      error ctx0 "E0202" item.Hir.ispan
                        ("`" ^ name ^ "` re-exports `" ^ target.rt_name
                       ^ "`, which is not `pub` in its defining module, \
                          so                           re-exporting it as \
                          `pub` would widen its                           \
                          visibility. Mark `" ^ target.rt_name
                       ^ "` as `pub` where it is defined, or keep \
                          this                           re-export private");
                    { item with Hir.idesc = Hir.Item_pruned }
                | None -> item)
            | _ -> item)
        | _ -> item)
      items
  in
  if has_errors ctx then Error (diagnostics ctx)
  else
    Ok
      {
        Hir.mname = name;
        mitems = items;
        mexports;
        mwarnings = diagnostics ctx;
        mmust_consume =
          List.sort_uniq compare
            (Typeck_must_consume.join_handle_decl
             :: Typeck_must_consume.backdrop_surface_decls
            @ must_consume_decls @ imported.must_consume_decls
            @ imported_must_consume);
        msynchronized = ctx.synchronized_types;
      }
