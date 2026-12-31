open Va_base

(* Unused declaration warnings (D-DIA-6). *)

let unused_warnings_of_file ?(config = Driver_lint_config.default) ?tracker
    (file : Va_syntax.Ast.file) =
  let tracker =
    match tracker with
    | Some t -> t
    | None -> Driver_lint_allow.create config file
  in
  let level = Driver_lint_config.level_of config "unused" in
  let module Ast = Va_syntax.Ast in
  let refs = ref [] in
  let add_ref (id : Ast.ident) = refs := (id.name, id.nspan) :: !refs in
  let rec walk_expr (e : Ast.expr) =
    (match e.edesc with
    | Ast.Expr_name ids -> List.iter add_ref ids
    | Ast.Expr_record (Some ids, _) -> List.iter add_ref ids
    | Ast.Expr_literal lit
      when lit.lkind = Ast.Lit_string || lit.lkind = Ast.Lit_raw_string ->
        (* Named fmt captures such as "{name}" read the binding. *)
        let text = lit.ltext in
        let n = String.length text in
        let i = ref 0 in
        while !i < n do
          if text.[!i] = '{' && !i + 1 < n && text.[!i + 1] <> '{' then (
            let j = ref (!i + 1) in
            while
              !j < n
              &&
              match text.[!j] with
              | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true
              | _ -> false
            do
              incr j
            done;
            if !j > !i + 1 then
              refs :=
                (String.sub text (!i + 1) (!j - !i - 1), lit.lspan) :: !refs;
            i := !j)
          else incr i
        done
    | _ -> ());
    walk_desc e.edesc
  and walk_desc = function
    | Ast.Expr_binary (_, a, b) ->
        walk_expr a;
        walk_expr b
    | Ast.Expr_unary (_, a) -> walk_expr a
    | Ast.Expr_call (callee, args) ->
        walk_expr callee;
        List.iter (fun (a : Ast.arg) -> walk_expr a.arg_expr) args
    | Ast.Expr_block blk | Ast.Expr_comptime blk | Ast.Expr_unsafe blk ->
        walk_block blk
    | Ast.Expr_if ife -> (
        walk_expr ife.if_cond;
        walk_block ife.if_then;
        match ife.if_else with
        | Some (Ast.Else_block b) -> walk_block b
        | Some (Ast.Else_if e) -> walk_expr e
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
    | Ast.Expr_list elems -> List.iter walk_expr elems
    | Ast.Expr_vec (lane_ty, elems) ->
        walk_ty lane_ty;
        List.iter walk_expr elems
    | Ast.Expr_record (_, fields) ->
        List.iter (fun (_, e) -> walk_expr e) fields
    | Ast.Expr_field (base, field) ->
        add_ref field;
        walk_expr base
    | Ast.Expr_index (base, index) ->
        walk_expr base;
        walk_expr index
    | Ast.Expr_slice (base, lo, hi, _) ->
        walk_expr base;
        Option.iter walk_expr lo;
        Option.iter walk_expr hi
    | Ast.Expr_range (lo, hi, _) ->
        Option.iter walk_expr lo;
        Option.iter walk_expr hi
    | Ast.Expr_propagate e | Ast.Expr_unwrap_optional e -> walk_expr e
    | Ast.Expr_tuple_index (base, _) -> walk_expr base
    | Ast.Expr_intrinsic (_, args) -> List.iter walk_expr args
    | Ast.Expr_type ty -> walk_ty ty
    | Ast.Expr_asm (_, operands) ->
        List.iter (fun (e, _) -> walk_expr e) operands
    | Ast.Expr_literal _ | Ast.Expr_name _ | Ast.Expr_dot_shorthand _
    | Ast.Expr_null | Ast.Expr_unreachable | Ast.Expr_invalid ->
        ()
  and walk_ty (ty : Ast.ty) =
    match ty.tdesc with
    | Ast.Ty_name ids -> List.iter add_ref ids
    | Ast.Ty_optional t
    | Ast.Ty_pointer t
    | Ast.Ty_many_pointer t
    | Ast.Ty_slice (_, t) ->
        walk_ty t
    | Ast.Ty_sentinel_pointer (_, t) -> walk_ty t
    | Ast.Ty_array (len, t) ->
        walk_expr len;
        walk_ty t
    | Ast.Ty_tuple ts | Ast.Ty_union ts -> List.iter walk_ty ts
    | Ast.Ty_record fields ->
        List.iter (fun (f : Ast.field) -> walk_ty f.fty) fields
    | Ast.Ty_fn sig_ -> walk_sig sig_
    | Ast.Ty_applied (ids, args) ->
        List.iter add_ref ids;
        List.iter walk_ty args
    | Ast.Ty_error | Ast.Ty_literal _ | Ast.Ty_null | Ast.Ty_invalid -> ()
  and walk_sig (sig_ : Ast.fn_sig) =
    List.iter (fun (p : Ast.param) -> Option.iter walk_ty p.pty) sig_.params;
    Option.iter walk_ty sig_.ret
  and walk_block (blk : Ast.block) = List.iter walk_stmt blk.bstmts
  and walk_stmt (s : Ast.stmt) =
    match s.sdesc with
    | Ast.Stmt_expr e -> walk_expr e
    | Ast.Stmt_decl item -> walk_item item
    | Ast.Stmt_assign (target, _, e) ->
        (match target with
        | Ast.Target_expr te -> walk_expr te
        | Ast.Target_pattern _ -> ());
        walk_expr e
    | Ast.Stmt_return e -> Option.iter walk_expr e
    | Ast.Stmt_break (_, e) -> Option.iter walk_expr e
    | Ast.Stmt_continue _ | Ast.Stmt_invalid -> ()
    | Ast.Stmt_defer e | Ast.Stmt_errdefer e -> walk_expr e
    | Ast.Stmt_for (_, _, iter, body) ->
        walk_expr iter;
        walk_block body
  and walk_item (item : Ast.item) =
    match item.idesc with
    | Ast.Item_fn f ->
        Option.iter walk_ty f.fowner;
        walk_sig f.fsig;
        Option.iter walk_block f.fbody
    | Ast.Item_struct s ->
        List.iter (fun (f : Ast.field) -> walk_ty f.fty) s.sfields
    | Ast.Item_enum e ->
        Option.iter walk_ty e.ebacking;
        List.iter
          (fun (v : Ast.variant) ->
            List.iter (fun (f : Ast.field) -> walk_ty f.fty) v.vpayload;
            Option.iter walk_expr v.vdiscriminant)
          e.evariants
    | Ast.Item_type_alias a -> walk_ty a.tty
    | Ast.Item_binding b ->
        Option.iter walk_ty b.bty;
        Option.iter walk_expr b.binit
    | Ast.Item_test t -> walk_block t.test_body
    | Ast.Item_comptime (_, e) -> walk_expr e
    | Ast.Item_invalid -> ()
  in
  List.iter walk_item file.fitems;
  (* Index references by name: the naive scan is quadratic in file
     size (every declaration against every reference), which made
     unused warnings a visible slice of editor diagnostics latency
     on large files. Keep up to two distinct spans per name, which
     is all [is_used] needs to tell a use from the declaration. *)
  let ref_spans = Hashtbl.create 256 in
  List.iter
    (fun (name, span) ->
      match Hashtbl.find_opt ref_spans name with
      | None -> Hashtbl.replace ref_spans name [ span ]
      | Some spans ->
          if List.length spans < 2 && not (List.mem span spans) then
            Hashtbl.replace ref_spans name (span :: spans))
    !refs;
  let is_used name decl_span =
    match Hashtbl.find_opt ref_spans name with
    | None -> false
    | Some spans -> List.exists (fun span -> span <> decl_span) spans
  in
  let warn item span message =
    if level = Va_base.Lint_family.Allow then []
    else if
      Driver_lint_allow.suppresses tracker
        (Driver_lint_allow.records_of_item tracker item)
        "unused"
    then []
    else
      let make =
        if level = Va_base.Lint_family.Warn then Diagnostic.warning
        else Diagnostic.error
      in
      [ make ~code:"W0001" ~span message ]
  in
  List.concat_map
    (fun (item : Ast.item) ->
      match item.idesc with
      | Ast.Item_fn f ->
          let fn_warn =
            if
              f.fvis = Ast.Private && f.fowner = None && f.fname.name <> "main"
              && (not (String.starts_with ~prefix:"__va_" f.fname.name))
              && f.fextern = None
              && not (is_used f.fname.name f.fname.nspan)
            then
              warn item f.fname.nspan ("unused function `" ^ f.fname.name ^ "`")
            else []
          in
          let param_warns =
            match f.fbody with
            | None -> []
            | Some _ ->
                List.concat_map
                  (fun (p : Ast.param) ->
                    match p.pdesc with
                    | Ast.Param_name id
                      when (not (String.starts_with ~prefix:"_" id.name))
                           && not (is_used id.name id.nspan) ->
                        warn item id.nspan ("unused parameter `" ^ id.name ^ "`")
                    | _ -> [])
                  f.fsig.params
          in
          fn_warn @ param_warns
      | Ast.Item_binding b -> (
          match b.bpattern.pat_desc with
          | Ast.Pat_name id
            when b.bvis = Ast.Private
                 && (not (String.starts_with ~prefix:"_" id.name))
                 && not (is_used id.name id.nspan) ->
              let is_import =
                match b.binit with
                | Some { Ast.edesc = Ast.Expr_intrinsic (name, _); _ } ->
                    name.name = "import"
                | _ -> false
              in
              warn item id.nspan
                ((if is_import then "unused import `" else "unused constant `")
                ^ id.name ^ "`")
          | _ -> [])
      | Ast.Item_struct s
        when s.svis = Ast.Private
             && (not (String.starts_with ~prefix:"_" s.sname.name))
             && not (is_used s.sname.name s.sname.nspan) ->
          warn item s.sname.nspan ("unused type `" ^ s.sname.name ^ "`")
      | Ast.Item_enum e
        when e.evis = Ast.Private
             && (not (String.starts_with ~prefix:"_" e.ename.name))
             && not (is_used e.ename.name e.ename.nspan) ->
          warn item e.ename.nspan ("unused type `" ^ e.ename.name ^ "`")
      | Ast.Item_type_alias a
        when a.tvis = Ast.Private
             && (not (String.starts_with ~prefix:"_" a.tname.name))
             && not (is_used a.tname.name a.tname.nspan) ->
          warn item a.tname.nspan ("unused type `" ^ a.tname.name ^ "`")
      | _ -> [])
    file.fitems

(* User module resolution (D-MOD): @import("path") relative to the importing
   file, directory modules via index.va, cycles rejected. Stdlib short names
   stay with the checker surface table (packages paused). *)

let unused_warnings target source =
  let file, _ = Va_syntax.Parser.parse_file_recover target source in
  unused_warnings_of_file file
