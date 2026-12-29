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

let rec expr_diverges (e : Hir.expr) =
  match e.Hir.ety with
  | Hir.Ty_never -> true
  | _ -> (
      match e.Hir.edesc with
      | Hir.Expr_if (_, _, then_block, Some else_branch) -> (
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
  | Hir.Stmt_decl _ | Hir.Stmt_assign _ | Hir.Stmt_defer _ | Hir.Stmt_errdefer _
  | Hir.Stmt_for _ | Hir.Stmt_invalid ->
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
