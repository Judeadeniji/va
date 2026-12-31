open Va_base
module Ast = Va_syntax.Ast
module Family = Lint_family

type record = {
  rname : string;
  rarg_span : Span.t;
  rfix_span : Span.t;
  ritem_span : Span.t;
  mutable rused : bool;
}

type t = { config : Driver_lint_config.t; records : record list }

let name_of r = r.rname

let records_of_attrs item_span (attrs : Ast.attribute list) =
  List.concat_map
    (fun (attr : Ast.attribute) ->
      if attr.aname.name <> "allow" then []
      else
        let args =
          List.filter_map
            (fun (a : Ast.expr) ->
              match a.edesc with
              | Ast.Expr_name [ id ] -> Some (id.name, a.espan)
              | Ast.Expr_type { Ast.tdesc = Ast.Ty_name [ id ]; _ } ->
                  Some (id.name, a.espan)
              | Ast.Expr_unreachable -> Some ("unreachable", a.espan)
              | _ -> None)
            attr.aargs
        in
        List.mapi
          (fun i (name, arg_span) ->
            let fix_span =
              match args with
              | [ _ ] -> attr.aspan
              | _ ->
                  if i + 1 < List.length args then
                    {
                      arg_span with
                      Span.end_off =
                        (snd (List.nth args (i + 1))).Span.start_off;
                    }
                  else
                    {
                      arg_span with
                      Span.start_off =
                        (snd (List.nth args (i - 1))).Span.end_off;
                    }
            in
            {
              rname = name;
              rarg_span = arg_span;
              rfix_span = fix_span;
              ritem_span = item_span;
              rused = false;
            })
          args)
    attrs

let collect_items (file : Ast.file) =
  let items = ref [] in
  let rec walk_item (item : Ast.item) =
    items := item :: !items;
    match item.idesc with
    | Ast.Item_fn f -> Option.iter walk_block f.fbody
    | Ast.Item_binding b -> Option.iter walk_expr b.binit
    | Ast.Item_test t -> walk_block t.test_body
    | Ast.Item_comptime (_, e) -> walk_expr e
    | Ast.Item_struct _ | Ast.Item_enum _ | Ast.Item_type_alias _
    | Ast.Item_invalid ->
        ()
  and walk_block (blk : Ast.block) = List.iter walk_stmt blk.bstmts
  and walk_stmt (s : Ast.stmt) =
    match s.sdesc with
    | Ast.Stmt_decl item -> walk_item item
    | Ast.Stmt_expr e | Ast.Stmt_defer e | Ast.Stmt_errdefer e -> walk_expr e
    | Ast.Stmt_assign (_, _, e) -> walk_expr e
    | Ast.Stmt_return e | Ast.Stmt_break (_, e) -> Option.iter walk_expr e
    | Ast.Stmt_for (_, _, iter, body) ->
        walk_expr iter;
        walk_block body
    | Ast.Stmt_continue _ | Ast.Stmt_invalid -> ()
  and walk_expr (e : Ast.expr) =
    match e.edesc with
    | Ast.Expr_block blk | Ast.Expr_unsafe blk | Ast.Expr_comptime blk ->
        walk_block blk
    | Ast.Expr_if ife -> (
        walk_expr ife.if_cond;
        walk_block ife.if_then;
        match ife.if_else with
        | Some (Ast.Else_block blk) -> walk_block blk
        | Some (Ast.Else_if inner) -> walk_expr inner
        | None -> ())
    | Ast.Expr_switch (scrut, arms) ->
        walk_expr scrut;
        List.iter
          (fun (arm : Ast.arm) ->
            Option.iter walk_expr arm.arm_guard;
            walk_block arm.arm_body)
          arms
    | Ast.Expr_while (_, cond, _, body) ->
        walk_expr cond;
        walk_block body
    | Ast.Expr_closure (_, body) -> walk_block body
    | Ast.Expr_binary (_, a, b) ->
        walk_expr a;
        walk_expr b
    | Ast.Expr_unary (_, a)
    | Ast.Expr_propagate a
    | Ast.Expr_unwrap_optional a
    | Ast.Expr_field (a, _)
    | Ast.Expr_tuple_index (a, _) ->
        walk_expr a
    | Ast.Expr_call (callee, args) ->
        walk_expr callee;
        List.iter (fun (a : Ast.arg) -> walk_expr a.arg_expr) args
    | Ast.Expr_list elems -> List.iter walk_expr elems
    | Ast.Expr_vec (_, elems) -> List.iter walk_expr elems
    | Ast.Expr_record (_, fields) ->
        List.iter (fun (_, fe) -> walk_expr fe) fields
    | Ast.Expr_index (a, b) ->
        walk_expr a;
        walk_expr b
    | Ast.Expr_slice (a, lo, hi, _) ->
        walk_expr a;
        Option.iter walk_expr lo;
        Option.iter walk_expr hi
    | Ast.Expr_range (lo, hi, _) ->
        Option.iter walk_expr lo;
        Option.iter walk_expr hi
    | Ast.Expr_intrinsic (_, args) -> List.iter walk_expr args
    | Ast.Expr_asm (_, operands) ->
        List.iter (fun (oe, _) -> walk_expr oe) operands
    | Ast.Expr_literal _ | Ast.Expr_name _ | Ast.Expr_dot_shorthand _
    | Ast.Expr_null | Ast.Expr_unreachable | Ast.Expr_type _ | Ast.Expr_invalid
      ->
        ()
  in
  List.iter walk_item file.fitems;
  List.rev !items

let create config file =
  let records =
    List.concat_map
      (fun (item : Ast.item) -> records_of_attrs item.ispan item.iattrs)
      (collect_items file)
  in
  { config; records }

let records_of_item t (item : Ast.item) =
  List.filter (fun r -> r.ritem_span = item.ispan) t.records

let matching active family =
  List.filter (fun r -> r.rname = family || r.rname = Family.group_name) active

let suppresses t active family =
  let level = Driver_lint_config.level_of t.config family in
  match matching active family with
  | [] -> false
  | records -> (
      match level with
      | Family.Allow -> false
      | Family.Forbid ->
          List.iter (fun r -> r.rused <- true) records;
          false
      | Family.Warn | Family.Deny ->
          List.iter (fun r -> r.rused <- true) records;
          true)

(* For diagnostics from other passes (typechecker, MIR flow): an
   allow on an item whose span contains the diagnostic suppresses
   it, with the same level rules as [suppresses]. *)
let suppresses_at t (span : Span.t) family =
  let active =
    List.filter
      (fun r ->
        r.ritem_span.Span.start_off <= span.Span.start_off
        && span.Span.end_off <= r.ritem_span.Span.end_off)
      t.records
  in
  suppresses t active family

let mark_used t active family =
  let level = Driver_lint_config.level_of t.config family in
  if level <> Family.Allow then
    List.iter (fun r -> r.rused <- true) (matching active family)

let finalize t =
  let unused_level = Driver_lint_config.level_of t.config "unused_allow" in
  List.filter_map
    (fun r ->
      if not (Family.is_known_name r.rname) then
        Some
          (Diagnostic.error ~code:"E0323" ~span:r.rarg_span
             (Printf.sprintf
                "unknown lint family `%s` in #[allow(...)]; known families \
                 are: %s"
                r.rname
                (String.concat ", " Family.names)))
      else
        let forbidden =
          if r.rname = Family.group_name then
            List.filter
              (fun f ->
                Driver_lint_config.level_of t.config f.Family.fname
                = Family.Forbid)
              Family.families
          else if Driver_lint_config.level_of t.config r.rname = Family.Forbid
          then match Family.find r.rname with Some f -> [ f ] | None -> []
          else []
        in
        match forbidden with
        | _ :: _ ->
            Some
              (Diagnostic.error ~code:"E0323" ~span:r.rarg_span
                 (Printf.sprintf
                    "#[allow(%s)] cannot lower %s: the package forbids it, and \
                     a local allow cannot override forbid. Remove the allow \
                     and fix the code, or change the level in va.toml"
                    r.rname
                    (String.concat ", "
                       (List.map
                          (fun f -> "`" ^ f.Family.fname ^ "`")
                          forbidden))))
        | [] -> (
            if r.rused || r.rname = "unused_allow" then None
            else
              match unused_level with
              | Family.Allow -> None
              | Family.Warn | Family.Deny | Family.Forbid ->
                  let make =
                    if unused_level = Family.Warn then Diagnostic.warning
                    else Diagnostic.error
                  in
                  Some
                    (make ~code:"W0028" ~span:r.rarg_span
                       ~fix:
                         {
                           Diagnostic.fix_title =
                             "Remove unused #[allow(" ^ r.rname ^ ")]";
                           fix_span = r.rfix_span;
                           fix_text = Some "";
                           fix_from_span = None;
                         }
                       (Printf.sprintf
                          "unused #[allow(%s)]: it suppresses nothing here, so \
                           it only hides future warnings; remove it"
                          r.rname))))
    t.records
  |> List.sort (fun (a : Diagnostic.t) b ->
      compare a.span.Span.start_off b.span.Span.start_off)
