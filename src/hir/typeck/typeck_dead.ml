open Typeck_state
module Ast = Va_syntax.Ast

let check checker ctx env (file : Ast.file) dead_items =
  let before = !(ctx.diags) in
  let dead_file = { file with Ast.fitems = dead_items } in
  (* Register dead types like taken types, shadowing taken names, so a
     dead declaration can build on other dead declarations exactly as
     it would if the branch were enabled. *)
  let dead_decls = Typeck_decls.collect_decls ctx dead_file in
  let dead_fns =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_fn { fname; fsig; fbody = Some body; _ } ->
            Some (fname.name, fsig, body)
        | Ast.Item_fn _ | Ast.Item_struct _ | Ast.Item_enum _
        | Ast.Item_type_alias _ | Ast.Item_binding _ | Ast.Item_test _
        | Ast.Item_comptime _ | Ast.Item_invalid ->
            None)
      dead_items
  in
  let dead_layouts =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_struct st ->
            Some (st.sname.name, Typeck_attrs.layout_of_attrs item.iattrs)
        | Ast.Item_fn _ | Ast.Item_enum _ | Ast.Item_type_alias _
        | Ast.Item_binding _ | Ast.Item_test _ | Ast.Item_comptime _
        | Ast.Item_invalid ->
            None)
      dead_items
  in
  let dead_imports =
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
        | Ast.Item_fn _ | Ast.Item_struct _ | Ast.Item_enum _
        | Ast.Item_type_alias _ | Ast.Item_binding _ | Ast.Item_test _
        | Ast.Item_comptime _ | Ast.Item_invalid ->
            None)
      dead_items
  in
  let dead_ctx =
    {
      ctx with
      decls = dead_decls;
      comptime_fns = dead_fns @ ctx.comptime_fns;
      struct_layouts = dead_layouts @ ctx.struct_layouts;
      import_aliases = dead_imports @ ctx.import_aliases;
      deprecated =
        List.filter_map
          (fun (item : Ast.item) ->
            match item.idesc with
            | Ast.Item_fn f -> (
                match Typeck_attrs.deprecated_of_attrs item.iattrs with
                | Some msg -> Some (f.fname.name, msg)
                | None -> None)
            | Ast.Item_struct _ | Ast.Item_enum _ | Ast.Item_type_alias _
            | Ast.Item_binding _ | Ast.Item_test _ | Ast.Item_comptime _
            | Ast.Item_invalid ->
                None)
          dead_items
        @ ctx.deprecated;
    }
  in
  (* Dead module constants evaluate like taken ones, so dead code can
     use them in types, array lengths, and bodies. *)
  let dead_consts, dead_widths, dead_failed, const_errors =
    Typeck_stmt_const.eval_module_consts dead_ctx dead_ctx.comptime_fns
      ctx.comptime_consts ctx.const_widths dead_items
  in
  List.iter (fun (span, msg) -> error ctx "E0318" span msg) const_errors;
  let dead_ctx =
    {
      dead_ctx with
      comptime_consts = dead_consts;
      const_widths = dead_widths;
      comptime_failed = dead_failed @ ctx.comptime_failed;
    }
  in
  (* Return inference for unannotated dead functions, same fixpoint as
     taken functions, so dead calls resolve return types. *)
  let dead_ctx =
    let rec iterate ctx rounds =
      if rounds <= 0 then ctx
      else
        let dead_env = Typeck_decls.module_env checker ctx dead_file in
        let env =
          Name_res.shadow_module env (Name_res.module_symbols dead_env)
        in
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
                  | Hir.Item_struct _ | Hir.Item_enum _ | Hir.Item_type_alias _
                  | Hir.Item_binding _ | Hir.Item_test _ | Hir.Item_pruned
                  | Hir.Item_invalid ->
                      None)
              | Ast.Item_fn _ | Ast.Item_struct _ | Ast.Item_enum _
              | Ast.Item_type_alias _ | Ast.Item_binding _ | Ast.Item_test _
              | Ast.Item_comptime _ | Ast.Item_invalid ->
                  None)
            dead_items
        in
        let merged =
          inferred
          @ List.filter
              (fun (n, _) -> not (List.mem_assoc n inferred))
              ctx.inferred_rets
        in
        if merged = ctx.inferred_rets then ctx
        else iterate { ctx with inferred_rets = merged } (rounds - 1)
    in
    iterate dead_ctx 10
  in
  let dead_env = Typeck_decls.module_env checker dead_ctx dead_file in
  let env = Name_res.shadow_module env (Name_res.module_symbols dead_env) in
  List.iter
    (fun item -> ignore (Typeck_item.check_item checker dead_ctx env item))
    dead_items;
  let fresh, old =
    List.partition (fun d -> not (List.memq d before)) !(ctx.diags)
  in
  ctx.diags :=
    old
    @ List.filter
        (fun (d : Va_base.Diagnostic.t) ->
          d.severity = Va_base.Diagnostic.Error)
        fresh
