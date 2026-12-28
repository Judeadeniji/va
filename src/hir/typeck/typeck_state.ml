open Va_base

type decls = {
  structs : (string * Hir.field list * Hir.visibility) list;
  enums : (string * bool * Hir.variant list * Hir.visibility) list;
  aliases : (string * Va_syntax.Ast.ty) list;
}

type ctx = {
  target : Target.t;
  builtin_aliases : string list;
  diags : Diagnostic.t list ref;
  decls : decls;
  unsafe_depth : int;
  ret_ty : Hir.ty option;
  in_defer : bool;
  in_comptime : bool;
  loops : (string option * Hir.ty option ref) list;
  narrowing : (string * Hir.ty * bool ref) list;
  user_modules : (string * (string * Hir.ty * Hir.visibility) list) list;
  comptime_consts : (string * Typeck_comptime.value) list;
  comptime_fns : Typeck_comptime.fn_decl list;
  comptime_params : (string * string list) list;
  inferred_rets : (string * Hir.ty) list;
  imported_structs : (string * Hir.field list) list;
}

type checker = {
  expr :
    ctx ->
    Name_res.env ->
    expected:Hir.ty option ->
    Va_syntax.Ast.expr ->
    Hir.expr;
  block :
    ctx ->
    Name_res.env ->
    expected:Hir.ty option ->
    Va_syntax.Ast.block ->
    Hir.block;
  stmt :
    ctx -> Name_res.env -> Va_syntax.Ast.stmt -> Name_res.env * Hir.stmt list;
  pattern :
    ctx ->
    Name_res.env ->
    Hir.ty ->
    bool ->
    Va_syntax.Ast.pattern ->
    Name_res.env * Hir.pattern;
  item : ctx -> Name_res.env -> Va_syntax.Ast.item -> Hir.item;
}

let make_ctx ~target ~builtin_aliases ?(user_modules = []) decls =
  {
    target;
    builtin_aliases;
    diags = ref [];
    decls;
    unsafe_depth = 0;
    ret_ty = None;
    in_defer = false;
    in_comptime = false;
    loops = [];
    narrowing = [];
    user_modules;
    comptime_consts = [];
    comptime_fns = [];
    comptime_params = [];
    inferred_rets = [];
    imported_structs = [];
  }

let error ctx code span message =
  ctx.diags := Diagnostic.error ~code ~span message :: !(ctx.diags)

(* Narrowing entries carry a validity cell so assignment, shadowing, or
   address-of in any nested block invalidates the narrowed type for all
   later reads, including after the enclosing branch (D-ERR-3). Branch
   entries are fresh cells consed over outer entries, so invalidating in
   one branch does not kill the sibling branch's own entry. *)
let invalidate_narrowing ctx name =
  List.iter (fun (n, _, valid) -> if n = name then valid := false) ctx.narrowing

let narrowing_ty ctx name =
  match
    List.find_opt (fun (n, _, valid) -> n = name && !valid) ctx.narrowing
  with
  | Some (_, ty, _) -> Some ty
  | None -> None

(* Names assigned, shadow-bound, or address-taken anywhere in a block.
   Loop bodies pre-invalidate narrowing for these names: the back edge
   makes a late assignment visible to early reads on the next iteration. *)
let mutated_names (root : Va_syntax.Ast.block) : string list =
  let module Ast = Va_syntax.Ast in
  let acc = ref [] in
  let add name = acc := name :: !acc in
  let rec root_name (e : Ast.expr) =
    match e.Ast.edesc with
    | Ast.Expr_name [ id ] -> add id.Ast.name
    | Ast.Expr_field (recv, _)
    | Ast.Expr_tuple_index (recv, _)
    | Ast.Expr_unary (Ast.Deref, recv) ->
        root_name recv
    | Ast.Expr_index (recv, idx) ->
        root_name recv;
        expr idx
    | Ast.Expr_slice (recv, lo, hi, _) ->
        root_name recv;
        Option.iter expr lo;
        Option.iter expr hi
    | _ -> expr e
  and pattern_names (p : Ast.pattern) =
    match p.Ast.pat_desc with
    | Ast.Pat_name id -> add id.Ast.name
    | Ast.Pat_tuple pats -> List.iter pattern_names pats
    | Ast.Pat_record (_, fields) ->
        List.iter (fun (_, sub) -> Option.iter pattern_names sub) fields
    | Ast.Pat_wildcard | Ast.Pat_literal _ | Ast.Pat_range _ | Ast.Pat_path _
    | Ast.Pat_invalid ->
        ()
  and expr (e : Ast.expr) =
    match e.Ast.edesc with
    | Ast.Expr_literal _ | Ast.Expr_null | Ast.Expr_name _
    | Ast.Expr_dot_shorthand _ | Ast.Expr_type _ | Ast.Expr_invalid
    | Ast.Expr_unreachable ->
        ()
    | Ast.Expr_unary (Ast.Addr, operand) -> root_name operand
    | Ast.Expr_unary (_, operand) -> expr operand
    | Ast.Expr_binary (_, a, b) ->
        expr a;
        expr b
    | Ast.Expr_range (a, b, _) ->
        Option.iter expr a;
        Option.iter expr b
    | Ast.Expr_call (callee, args) ->
        expr callee;
        List.iter (fun (a : Ast.arg) -> expr a.Ast.arg_expr) args
    | Ast.Expr_field (recv, _)
    | Ast.Expr_tuple_index (recv, _)
    | Ast.Expr_propagate recv
    | Ast.Expr_unwrap_optional recv ->
        expr recv
    | Ast.Expr_index (recv, idx) ->
        expr recv;
        expr idx
    | Ast.Expr_slice (recv, lo, hi, _) ->
        expr recv;
        Option.iter expr lo;
        Option.iter expr hi
    | Ast.Expr_list es -> List.iter expr es
    | Ast.Expr_record (_, fields) -> List.iter (fun (_, e) -> expr e) fields
    | Ast.Expr_block b | Ast.Expr_unsafe b | Ast.Expr_comptime b -> block b
    | Ast.Expr_if ife -> (
        expr ife.Ast.if_cond;
        Option.iter (fun id -> add id.Ast.name) ife.Ast.if_capture;
        block ife.Ast.if_then;
        match ife.Ast.if_else with
        | Some (Ast.Else_block b) -> block b
        | Some (Ast.Else_if e) -> expr e
        | None -> ())
    | Ast.Expr_switch (scrut, arms) ->
        expr scrut;
        List.iter
          (fun (arm : Ast.arm) ->
            List.iter (fun id -> add id.Ast.name) arm.Ast.arm_payload;
            Option.iter expr arm.Ast.arm_guard;
            block arm.Ast.arm_body)
          arms
    | Ast.Expr_while (_, cond, capture, body) ->
        expr cond;
        Option.iter (fun id -> add id.Ast.name) capture;
        block body
    | Ast.Expr_closure _ -> ()
    | Ast.Expr_intrinsic (_, args) -> List.iter expr args
    | Ast.Expr_asm (_, operands) -> List.iter (fun (e, _) -> expr e) operands
  and block (b : Ast.block) = List.iter stmt b.Ast.bstmts
  and stmt (s : Ast.stmt) =
    match s.Ast.sdesc with
    | Ast.Stmt_decl item -> (
        match item.Ast.idesc with
        | Ast.Item_binding b ->
            Option.iter expr b.Ast.binit;
            pattern_names b.Ast.bpattern
        | Ast.Item_fn _ | Ast.Item_struct _ | Ast.Item_enum _
        | Ast.Item_type_alias _ | Ast.Item_test _ | Ast.Item_comptime _
        | Ast.Item_invalid ->
            ())
    | Ast.Stmt_expr e | Ast.Stmt_defer e | Ast.Stmt_errdefer e -> expr e
    | Ast.Stmt_assign (target, _, rhs) ->
        (match target with
        | Ast.Target_expr place -> root_name place
        | Ast.Target_pattern pat -> pattern_names pat);
        expr rhs
    | Ast.Stmt_return e | Ast.Stmt_break (_, e) -> Option.iter expr e
    | Ast.Stmt_continue _ | Ast.Stmt_invalid -> ()
    | Ast.Stmt_for (_, pat, iterable, body) ->
        expr iterable;
        pattern_names pat;
        block body
  in
  block root;
  !acc

let diagnostics ctx = List.rev !(ctx.diags)
let has_errors ctx = !(ctx.diags) <> []
