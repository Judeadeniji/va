open Typeck_state
module T = Typeck_types

let is_void_like = function
  | Hir.Ty_void -> true
  | Hir.Ty_error_union (Hir.Ty_void, _) -> true
  | Hir.Ty_union members -> List.mem Hir.Ty_void members
  | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _ | Hir.Ty_char
  | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _
  | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_error_union _ | Hir.Ty_error
  | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
  | Hir.Ty_type | Hir.Ty_invalid ->
      false

(* Does a [break] in this block exit the loop labelled [label]
   (unlabelled breaks exit the innermost loop, so only count them
   at this level; a labelled break counts at any depth except
   inside a closure)? *)
let rec block_breaks_to label (block : Hir.block) =
  List.exists (stmt_breaks_to label true) block.Hir.bstmts

and stmt_breaks_to label innermost (stmt : Hir.stmt) =
  match stmt.Hir.sdesc with
  | Hir.Stmt_break (break_label, _) -> (
      match (label, break_label) with
      | Some wanted, Some actual -> wanted = actual
      | None, None -> innermost
      | _ -> false)
  | Hir.Stmt_decl item -> item_breaks_to label innermost item
  | Hir.Stmt_expr e | Hir.Stmt_defer e | Hir.Stmt_errdefer e ->
      expr_breaks_to label innermost e
  | Hir.Stmt_assign (target, _, rhs) ->
      (match target with
        | Hir.Target_expr e -> expr_breaks_to label innermost e
        | Hir.Target_pattern _ -> false)
      || expr_breaks_to label innermost rhs
  | Hir.Stmt_return e -> (
      match e with Some e -> expr_breaks_to label innermost e | None -> false)
  | Hir.Stmt_for (for_label, _, iterable, body) ->
      expr_breaks_to label innermost iterable
      || List.exists
           (stmt_breaks_to label (label <> None && label = for_label))
           body.Hir.bstmts
  | Hir.Stmt_continue _ | Hir.Stmt_invalid -> false

and item_breaks_to label innermost (item : Hir.item) =
  match item.Hir.idesc with
  | Hir.Item_binding { binit = Some init; _ } ->
      expr_breaks_to label innermost init
  | Hir.Item_binding _ | Hir.Item_fn _ | Hir.Item_struct _ | Hir.Item_enum _
  | Hir.Item_type_alias _ | Hir.Item_test _ | Hir.Item_pruned | Hir.Item_invalid
    ->
      false

and expr_breaks_to label innermost (e : Hir.expr) =
  match e.Hir.edesc with
  | Hir.Expr_while (while_label, cond, _, body) ->
      expr_breaks_to label innermost cond
      || List.exists
           (stmt_breaks_to label (label <> None && label = while_label))
           body.Hir.bstmts
  | Hir.Expr_if (cond, _, then_block, else_branch, _) -> (
      expr_breaks_to label innermost cond
      || block_breaks_to_at label innermost then_block
      ||
      match else_branch with
      | Some (Hir.Else_block b) -> block_breaks_to_at label innermost b
      | Some (Hir.Else_if e2) -> expr_breaks_to label innermost e2
      | None -> false)
  | Hir.Expr_switch (scrutinee, arms) ->
      expr_breaks_to label innermost scrutinee
      || List.exists
           (fun (arm : Hir.arm) ->
             (match arm.Hir.aguard with
               | Some guard -> expr_breaks_to label innermost guard
               | None -> false)
             || block_breaks_to_at label innermost arm.Hir.abody)
           arms
  | Hir.Expr_block b | Hir.Expr_unsafe b | Hir.Expr_comptime b ->
      block_breaks_to_at label innermost b
  | Hir.Expr_call (_, callee, args) ->
      expr_breaks_to label innermost callee
      || List.exists
           (fun (arg : Hir.arg) -> expr_breaks_to label innermost arg.Hir.aexpr)
           args
  | Hir.Expr_unary (_, operand)
  | Hir.Expr_field (operand, _)
  | Hir.Expr_tuple_index (operand, _)
  | Hir.Expr_propagate operand
  | Hir.Expr_unwrap_optional operand ->
      expr_breaks_to label innermost operand
  | Hir.Expr_binary (_, lhs, rhs) | Hir.Expr_index (lhs, rhs) ->
      expr_breaks_to label innermost lhs || expr_breaks_to label innermost rhs
  | Hir.Expr_range (lo, hi, _) ->
      List.exists
        (expr_breaks_to label innermost)
        (Option.to_list lo @ Option.to_list hi)
  | Hir.Expr_slice (base, lo, hi, _) ->
      expr_breaks_to label innermost base
      || List.exists
           (expr_breaks_to label innermost)
           (Option.to_list lo @ Option.to_list hi)
  | Hir.Expr_list elems -> List.exists (expr_breaks_to label innermost) elems
  | Hir.Expr_record (_, fields) ->
      List.exists (fun (_, v) -> expr_breaks_to label innermost v) fields
  | Hir.Expr_intrinsic (_, _, _, args) ->
      List.exists (expr_breaks_to label innermost) args
  | Hir.Expr_asm (_, operands) ->
      List.exists (fun (v, _) -> expr_breaks_to label innermost v) operands
  | Hir.Expr_literal _ | Hir.Expr_null | Hir.Expr_name _
  | Hir.Expr_dot_shorthand _ | Hir.Expr_closure _ | Hir.Expr_type _
  | Hir.Expr_unreachable | Hir.Expr_invalid ->
      false

and block_breaks_to_at label innermost (block : Hir.block) =
  List.exists (stmt_breaks_to label innermost) block.Hir.bstmts

let rec expr_diverges (e : Hir.expr) =
  match e.Hir.ety with
  | Hir.Ty_never -> true
  | _ -> (
      match e.Hir.edesc with
      | Hir.Expr_if (_, _, then_block, Some else_branch, true) -> (
          (* Compile-time-pruned conditional: the taken side is the
             non-empty one, and in this instantiation it always runs.
             The untaken side is checked in the instantiations that
             take it. *)
          block_diverges then_block
          ||
          match else_branch with
          | Hir.Else_block b -> block_diverges b
          | Hir.Else_if e2 -> expr_diverges e2)
      | Hir.Expr_if (_, _, then_block, Some else_branch, false) -> (
          block_diverges then_block
          &&
          match else_branch with
          | Hir.Else_block b -> block_diverges b
          | Hir.Else_if e2 -> expr_diverges e2)
      | Hir.Expr_switch (_, arms) ->
          arms <> []
          && List.for_all
               (fun (arm : Hir.arm) -> block_diverges arm.Hir.abody)
               arms
      | Hir.Expr_block b | Hir.Expr_unsafe b | Hir.Expr_comptime b ->
          block_diverges b
      | Hir.Expr_while (label, cond, None, body) -> (
          (* [while true] with no [break] aimed at it never falls
             through; returns and panics inside only leave by
             diverging. *)
          match cond.Hir.edesc with
          | Hir.Expr_literal (Hir.Lit_bool, "true") ->
              not (block_breaks_to label body)
          | _ -> false)
      | Hir.Expr_literal _ | Hir.Expr_null | Hir.Expr_name _
      | Hir.Expr_dot_shorthand _ | Hir.Expr_unary _ | Hir.Expr_binary _
      | Hir.Expr_range _ | Hir.Expr_call _ | Hir.Expr_field _
      | Hir.Expr_tuple_index _ | Hir.Expr_index _ | Hir.Expr_slice _
      | Hir.Expr_propagate _ | Hir.Expr_unwrap_optional _ | Hir.Expr_list _
      | Hir.Expr_record _ | Hir.Expr_if _ | Hir.Expr_while _
      | Hir.Expr_closure _ | Hir.Expr_intrinsic _ | Hir.Expr_type _
      | Hir.Expr_asm _ | Hir.Expr_unreachable | Hir.Expr_invalid ->
          false)

and stmt_diverges (stmt : Hir.stmt) =
  match stmt.Hir.sdesc with
  | Hir.Stmt_return _ | Hir.Stmt_break _ | Hir.Stmt_continue _ -> true
  | Hir.Stmt_expr e -> expr_diverges e
  | Hir.Stmt_decl { Hir.idesc = Hir.Item_binding { binit = Some init; _ }; _ }
    ->
      expr_diverges init
  | Hir.Stmt_assign (_, _, rhs) -> expr_diverges rhs
  | Hir.Stmt_decl _ | Hir.Stmt_defer _ | Hir.Stmt_errdefer _ | Hir.Stmt_for _
  | Hir.Stmt_invalid ->
      false

and block_diverges (block : Hir.block) =
  List.exists stmt_diverges block.Hir.bstmts

let last_expr (body : Hir.block) =
  match List.rev body.Hir.bstmts with
  | { Hir.sdesc = Hir.Stmt_expr e; _ } :: _ -> Some e
  | _ -> None

let finish ctx ~name ~span ~annotated ~returns ~body =
  let inferred =
    List.fold_left
      (fun acc (ty, rspan) ->
        match acc with
        | None -> Some ty
        | Some existing -> (
            match T.unify ctx existing ty with
            | Some unified -> Some unified
            | None ->
                if annotated = None then
                  error ctx "E0320" rspan
                    ("this return gives " ^ Hir_pp.ty_to_string ty ^ ", but "
                   ^ name ^ " already returns "
                    ^ Hir_pp.ty_to_string existing
                    ^ " on another path. Make the returns agree, or write the \
                       return type on " ^ name
                    ^ " so the mismatch is checked against it");
                Some existing))
      None returns
  in
  let ret =
    match annotated with
    | Some t -> t
    | None -> Option.value inferred ~default:Hir.Ty_void
  in
  let diverges = block_diverges body in
  (* A discarded error-union last expression: the error would vanish.
     Non-last discards stay allowed (for example `fmt.println(...)`). *)
  (match last_expr body with
  | Some e
    when (not diverges)
         && match e.Hir.ety with Hir.Ty_error_union _ -> true | _ -> false ->
      let hint =
        if is_void_like ret then
          "Propagate it with `?`, handle it with `switch`, or write `return` \
           in front of it"
        else "Write `return` in front of it, or handle the error"
      in
      error ctx "E0310" e.Hir.espan
        ("this value can be an error ("
        ^ Hir_pp.ty_to_string e.Hir.ety
        ^ "), and the last expression of a function body is not returned \
           automatically, so the error would be silently dropped. " ^ hint
        ^
        if ret = Hir.Ty_void then
          ", or change the return type to `"
          ^ Hir_pp.ty_to_string e.Hir.ety
          ^ "`"
        else "")
  | _ -> ());
  (if
     (not diverges)
     && (not (is_void_like ret))
     && ret <> Hir.Ty_never && ret <> Hir.Ty_invalid
   then
     let last_hint =
       match last_expr body with
       | Some e when e.Hir.ety <> Hir.Ty_void && e.Hir.ety <> Hir.Ty_never ->
           " The last expression is not returned automatically; write `return` \
            in front of it if that is the value you meant."
       | _ -> ""
     in
     error ctx "E0314" span
       (name ^ " can finish without returning a value of type "
      ^ Hir_pp.ty_to_string ret
      ^ ". Add `return ...` on every path that reaches the end." ^ last_hint));
  ret
