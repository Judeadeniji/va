module Ast = Va_syntax.Ast

let uniq = List.sort_uniq compare

(* Member names referenced through [alias] in kept items, and whether
   the module value itself escapes (demand everything). *)
let alias_use alias items =
  let members = ref [] in
  let whole = ref false in
  let rec expr (e : Ast.expr) =
    match e.Ast.edesc with
    | Ast.Expr_name ({ Ast.name; _ } :: { Ast.name = member; _ } :: _)
      when name = alias ->
        members := member :: !members
    | Ast.Expr_name [ { Ast.name; _ } ] when name = alias -> whole := true
    | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ { Ast.name; _ } ]; _ }, id)
      when name = alias ->
        members := id.Ast.name :: !members
    | _ -> expr_children e
  and expr_children (e : Ast.expr) =
    match e.Ast.edesc with
    | Ast.Expr_name _ | Ast.Expr_dot_shorthand _ | Ast.Expr_literal _
    | Ast.Expr_null | Ast.Expr_unreachable | Ast.Expr_invalid ->
        ()
    | Ast.Expr_unary (_, s)
    | Ast.Expr_propagate s
    | Ast.Expr_unwrap_optional s
    | Ast.Expr_tuple_index (s, _) ->
        expr s
    | Ast.Expr_binary (_, a, b) ->
        expr a;
        expr b
    | Ast.Expr_range (lo, hi, _) ->
        Option.iter expr lo;
        Option.iter expr hi
    | Ast.Expr_call (callee, args) ->
        expr callee;
        List.iter (fun (a : Ast.arg) -> expr a.Ast.arg_expr) args
    | Ast.Expr_field (s, _) -> expr s
    | Ast.Expr_index (a, b) ->
        expr a;
        expr b
    | Ast.Expr_slice (s, lo, hi, _) ->
        expr s;
        Option.iter expr lo;
        Option.iter expr hi
    | Ast.Expr_list es -> List.iter expr es
    | Ast.Expr_vec (t, es) ->
        ty t;
        List.iter expr es
    | Ast.Expr_record (path, fields) ->
        (match path with
        | Some ({ Ast.name; _ } :: { Ast.name = member; _ } :: _)
          when name = alias ->
            members := member :: !members
        | Some [ { Ast.name; _ } ] when name = alias -> whole := true
        | _ -> ());
        List.iter (fun (_, e) -> expr e) fields
    | Ast.Expr_block b -> block b
    | Ast.Expr_if if_ -> (
        expr if_.Ast.if_cond;
        block if_.Ast.if_then;
        match if_.Ast.if_else with
        | Some (Ast.Else_block b) -> block b
        | Some (Ast.Else_if e) -> expr e
        | None -> ())
    | Ast.Expr_switch (s, arms) ->
        expr s;
        List.iter
          (fun (arm : Ast.arm) ->
            Option.iter expr arm.Ast.arm_guard;
            block arm.Ast.arm_body)
          arms
    | Ast.Expr_while (_, cond, _, body) ->
        expr cond;
        block body
    | Ast.Expr_closure (sig_, body) ->
        sig_ |> sig_tys;
        block body
    | Ast.Expr_intrinsic (_, args) -> List.iter expr args
    | Ast.Expr_type t -> ty t
    | Ast.Expr_unsafe b | Ast.Expr_comptime b -> block b
    | Ast.Expr_asm (_, operands) -> List.iter (fun (e, _) -> expr e) operands
  and ty (t : Ast.ty) =
    match t.Ast.tdesc with
    | Ast.Ty_name ({ Ast.name; _ } :: { Ast.name = member; _ } :: _)
      when name = alias ->
        members := member :: !members
    | Ast.Ty_name [ { Ast.name; _ } ] when name = alias -> whole := true
    | Ast.Ty_applied (path, args) ->
        (match path with
        | { Ast.name; _ } :: { Ast.name = member; _ } :: _ when name = alias ->
            members := member :: !members
        | _ -> ());
        List.iter ty args
    | Ast.Ty_optional t
    | Ast.Ty_pointer t
    | Ast.Ty_many_pointer t
    | Ast.Ty_slice (_, t) ->
        ty t
    | Ast.Ty_sentinel_pointer (s, t) ->
        Option.iter expr s;
        ty t
    | Ast.Ty_array (size, t) ->
        expr size;
        ty t
    | Ast.Ty_tuple ts | Ast.Ty_union ts -> List.iter ty ts
    | Ast.Ty_record fields ->
        List.iter (fun (f : Ast.field) -> ty f.Ast.fty) fields
    | Ast.Ty_fn s -> sig_tys s
    | Ast.Ty_name _ | Ast.Ty_error | Ast.Ty_literal _ | Ast.Ty_null
    | Ast.Ty_invalid ->
        ()
  and sig_tys (s : Ast.fn_sig) =
    List.iter (fun (p : Ast.param) -> Option.iter ty p.Ast.pty) s.Ast.params;
    Option.iter ty s.Ast.ret
  and block (b : Ast.block) = List.iter stmt b.Ast.bstmts
  and stmt (s : Ast.stmt) =
    match s.Ast.sdesc with
    | Ast.Stmt_decl item -> item_walk item
    | Ast.Stmt_expr e | Ast.Stmt_defer e | Ast.Stmt_errdefer e -> expr e
    | Ast.Stmt_assign (target, _, e) ->
        (match target with
        | Ast.Target_expr e -> expr e
        | Ast.Target_pattern _ -> ());
        expr e
    | Ast.Stmt_return e | Ast.Stmt_break (_, e) -> Option.iter expr e
    | Ast.Stmt_continue _ | Ast.Stmt_invalid -> ()
    | Ast.Stmt_for (_, _, iterable, body) ->
        expr iterable;
        block body
  and item_walk (item : Ast.item) =
    match item.Ast.idesc with
    | Ast.Item_fn { fowner; fsig; fbody; _ } ->
        Option.iter ty fowner;
        sig_tys fsig;
        Option.iter block fbody
    | Ast.Item_struct { sfields; _ } ->
        List.iter (fun (f : Ast.field) -> ty f.Ast.fty) sfields
    | Ast.Item_enum { ebacking; evariants; _ } ->
        Option.iter ty ebacking;
        List.iter
          (fun (v : Ast.variant) ->
            List.iter (fun (f : Ast.field) -> ty f.Ast.fty) v.Ast.vpayload;
            Option.iter expr v.Ast.vdiscriminant)
          evariants
    | Ast.Item_type_alias { tty; _ } -> ty tty
    | Ast.Item_binding binding ->
        Option.iter ty binding.Ast.bty;
        Option.iter expr binding.Ast.binit
    | Ast.Item_test { test_body; _ } -> block test_body
    | Ast.Item_comptime (_, e) -> expr e
    | Ast.Item_invalid -> ()
  in
  List.iter item_walk items;
  (!whole, uniq !members)
