open Typeck_state
open Typeck_sync_types

let rec walk_block env (block : Hir.block) =
  ignore (List.fold_left (fun env stmt -> walk_stmt env stmt) env block.bstmts)

and walk_stmt env (stmt : Hir.stmt) =
  match stmt.sdesc with
  | Hir.Stmt_decl item -> (
      match item.idesc with
      | Hir.Item_binding { bpattern; binit; _ } ->
          Option.iter (walk_expr env ~allow_taint:true) binit;
          let init_tainted =
            match binit with
            | Some init ->
                tainted env init || is_synchronized_ty env.ctx init.ety
            | None -> false
          in
          if init_tainted then
            { env with tainted = pattern_names bpattern @ env.tainted }
          else env
      | Hir.Item_fn { fname; fparams; fret; fvis; fextern; fbody; _ } ->
          let nested =
            {
              fname;
              fvis;
              fparams =
                List.map (fun (p : Hir.param) -> (p.pname, p.pty)) fparams;
              fret;
              fextern;
              fbody;
              fspan = item.ispan;
            }
          in
          (match fbody with
          | Some body ->
              walk_block
                {
                  env with
                  params = param_names nested @ env.params;
                  visited = fname :: env.visited;
                }
                body
          | None -> ());
          env
      | Hir.Item_struct _ | Hir.Item_enum _ | Hir.Item_type_alias _
      | Hir.Item_test _ | Hir.Item_pruned | Hir.Item_invalid ->
          env)
  | Hir.Stmt_expr e | Hir.Stmt_defer e | Hir.Stmt_errdefer e ->
      walk_expr env ~allow_taint:false e;
      env
  | Hir.Stmt_assign (target, _, rhs) ->
      (match target with
      | Hir.Target_expr place ->
          if tainted env place then
            fail "it assigns through a place derived from the receiver";
          (match place.edesc with
          | Hir.Expr_unary (Va_syntax.Ast.Deref, _)
          | Hir.Expr_index _ | Hir.Expr_slice _ ->
              fail "it assigns through a pointer, index, or slice place"
          | _ -> ());
          walk_expr env ~allow_taint:false place
      | Hir.Target_pattern pat ->
          if tainted env rhs then
            fail "it destructures a value derived from the receiver";
          ignore pat);
      if tainted env rhs then
        fail "it stores a value derived from the receiver into a place";
      walk_expr env ~allow_taint:false rhs;
      env
  | Hir.Stmt_return e ->
      Option.iter (walk_expr env ~allow_taint:true) e;
      env
  | Hir.Stmt_break (_, e) ->
      Option.iter (walk_expr env ~allow_taint:false) e;
      env
  | Hir.Stmt_continue _ | Hir.Stmt_invalid -> env
  | Hir.Stmt_for (_, pat, iterable, body) ->
      if tainted env iterable then
        fail "it iterates over a value derived from the receiver";
      walk_expr env ~allow_taint:false iterable;
      walk_block env body;
      ignore pat;
      env

and walk_expr env ~allow_taint (e : Hir.expr) =
  let walk = walk_expr env ~allow_taint:false in
  (match e.edesc with
  | Hir.Expr_unary (Va_syntax.Ast.Deref, _) -> fail "it dereferences a pointer"
  | Hir.Expr_unary (Va_syntax.Ast.Addr, operand) ->
      if tainted env operand then
        fail "it takes the address of a value derived from the receiver";
      (match operand.edesc with
      | Hir.Expr_name [ name ] when List.mem name env.params ->
          fail "it takes the address of a parameter"
      | Hir.Expr_field (base, _) when tainted env base ->
          fail "it takes the address of a field of the receiver"
      | _ -> ());
      walk operand
  | Hir.Expr_index (base, index) ->
      (match base.ety with
      | Hir.Ty_array _ when not (tainted env base) -> ()
      | _ -> fail "it indexes into a slice, string, or derived value");
      walk base;
      walk index
  | Hir.Expr_slice (base, lo, hi, _) ->
      (match base.ety with
      | Hir.Ty_array _ when not (tainted env base) -> ()
      | _ -> fail "it slices a value that may alias shared state");
      walk base;
      Option.iter walk lo;
      Option.iter walk hi
  | Hir.Expr_call (kind, callee, args) -> walk_call env kind callee args e
  | Hir.Expr_closure (_, params, captures, body) ->
      List.iter
        (fun (name, _) ->
          if List.mem name env.tainted then
            fail "it captures a value derived from the receiver in a closure")
        captures;
      walk_block
        { env with params = List.map (fun (n, _, _) -> n) params @ env.params }
        body
  | Hir.Expr_asm _ -> fail "it contains inline assembly"
  | Hir.Expr_name [ name ] ->
      if List.mem name env.var_globals then
        fail ("it accesses the mutable module global `" ^ name ^ "`")
  | Hir.Expr_name _ | Hir.Expr_literal _ | Hir.Expr_null
  | Hir.Expr_dot_shorthand _ | Hir.Expr_type _ | Hir.Expr_unreachable
  | Hir.Expr_invalid ->
      ()
  | Hir.Expr_unary (_, inner)
  | Hir.Expr_propagate inner
  | Hir.Expr_unwrap_optional inner ->
      walk_expr env ~allow_taint inner
  | Hir.Expr_binary (op, a, b) ->
      let allow =
        allow_taint
        ||
        match op with
        | Va_syntax.Ast.Eq | Va_syntax.Ast.Not_eq -> true
        | _ -> false
      in
      walk_expr env ~allow_taint:allow a;
      walk_expr env ~allow_taint:allow b
  | Hir.Expr_range (a, b, _) ->
      Option.iter walk a;
      Option.iter walk b
  | Hir.Expr_field (base, _) | Hir.Expr_tuple_index (base, _) ->
      walk_expr env ~allow_taint base
  | Hir.Expr_list elems -> List.iter (walk_expr env ~allow_taint) elems
  | Hir.Expr_record (_, fields) ->
      if exposes env.ctx [] e.ety then List.iter (fun (_, fe) -> walk fe) fields
      else List.iter (fun (_, fe) -> walk_expr env ~allow_taint:true fe) fields
  | Hir.Expr_block block | Hir.Expr_unsafe block | Hir.Expr_comptime block ->
      walk_block env block
  | Hir.Expr_if (cond, capture, then_block, else_branch, _) -> (
      walk cond;
      let env =
        match capture with
        | Some name when tainted env cond ->
            { env with tainted = name :: env.tainted }
        | _ -> env
      in
      walk_block env then_block;
      match else_branch with
      | Some (Hir.Else_block b) -> walk_block env b
      | Some (Hir.Else_if inner) -> walk_expr env ~allow_taint inner
      | None -> ())
  | Hir.Expr_switch (scrut, arms) ->
      if tainted env scrut then
        fail "it switches on a value derived from the receiver";
      walk scrut;
      List.iter
        (fun (arm : Hir.arm) ->
          Option.iter walk arm.aguard;
          walk_block env arm.abody)
        arms
  | Hir.Expr_while (_, cond, capture, body) ->
      walk cond;
      let env =
        match capture with
        | Some name when tainted env cond ->
            { env with tainted = name :: env.tainted }
        | _ -> env
      in
      walk_block env body
  | Hir.Expr_intrinsic (name, _, _, args) ->
      if name = "ptr_cast" then List.iter (walk_expr env ~allow_taint) args
      else if List.exists (fun a -> tainted env a) args then
        fail ("it passes a derived value to the intrinsic @" ^ name)
      else List.iter walk args);
  if tainted env e && not allow_taint then
    match e.edesc with
    | Hir.Expr_call _ | Hir.Expr_record _ | Hir.Expr_list _ | Hir.Expr_block _
    | Hir.Expr_unsafe _ | Hir.Expr_comptime _ | Hir.Expr_if _ ->
        (* Call and aggregate results are checked through their callee
           and parts above, and through the sink that consumes them
           (assignment, argument, return) at the parent. *)
        ()
    | _ -> fail "it uses a value derived from the receiver directly"

and walk_call env kind callee args _whole =
  let arg_exprs = List.map (fun (a : Hir.arg) -> a.aexpr) args in
  let walk_plain () = List.iter (walk_expr env ~allow_taint:false) arg_exprs in
  let reject_tainted_args what =
    if List.exists (tainted env) arg_exprs then
      fail ("it passes a value derived from the receiver to " ^ what)
  in
  match callee.edesc with
  | Hir.Expr_name [ name ] -> (
      match List.find_opt (fun f -> f.fname = name) env.fns with
      | Some helper when helper.fextern <> None ->
          if not (String.starts_with ~prefix:"__va_" name) then
            fail
              ("it calls the extern function `" ^ name
             ^ "`, which is not a runtime primitive the compiler can classify");
          List.iter (walk_expr env ~allow_taint:true) arg_exprs
      | Some helper -> (
          if List.mem name env.visited then
            fail ("it recurses through `" ^ name ^ "`");
          if
            exposes env.ctx [] helper.fret
            && List.exists (tainted env) arg_exprs
          then
            fail
              ("it calls `" ^ name
             ^ "`, which returns a pointer, slice, or reference");
          List.iter (walk_expr env ~allow_taint:true) arg_exprs;
          let helper_tainted =
            List.filter_map
              (fun ((pname, _), arg) -> if tainted env arg then pname else None)
              (List.combine
                 (List.filteri
                    (fun i _ ->
                      i < List.length arg_exprs
                      && i < List.length helper.fparams)
                    helper.fparams)
                 (List.filteri
                    (fun i _ -> i < List.length helper.fparams)
                    arg_exprs))
          in
          match helper.fbody with
          | Some body ->
              walk_block
                {
                  env with
                  tainted = helper_tainted;
                  params = param_names helper;
                  visited = name :: env.visited;
                }
                body
          | None -> fail ("it calls `" ^ name ^ "`, which has no body"))
      | None ->
          reject_tainted_args ("`" ^ name ^ "`");
          walk_plain ())
  | Hir.Expr_name path ->
      reject_tainted_args ("`" ^ String.concat "." path ^ "`");
      walk_plain ()
  | Hir.Expr_field (base, method_name) -> (
      match base.ety with
      | Hir.Ty_module _ ->
          reject_tainted_args ("`" ^ method_name ^ "`");
          walk_plain ()
      | _ -> (
          (* Method call: the receiver may be derived only when its
             type is itself synchronized or a sync/atomic handle. *)
          let recv_ty =
            match base.ety with Hir.Ty_pointer inner -> inner | ty -> ty
          in
          let recv_ok =
            is_synchronized_ty env.ctx recv_ty
            || (match recv_ty with
              | Hir.Ty_named path -> is_backdrop_view_path env.ctx path
              | _ -> false)
            ||
            match recv_ty with
            | Hir.Ty_named path -> is_sync_handle_path (canonical env.ctx path)
            | _ -> false
          in
          if tainted env base && not recv_ok then
            fail
              ("it calls method `" ^ method_name
             ^ "` on a value derived from the receiver whose type is not \
                synchronized");
          walk_expr env ~allow_taint:true base;
          List.iter
            (fun arg ->
              if tainted env arg && not (is_synchronized_ty env.ctx arg.ety)
              then
                fail
                  ("it passes a value derived from the receiver to method `"
                 ^ method_name ^ "`");
              walk_expr env ~allow_taint:true arg)
            arg_exprs;
          (* A method defined in this module on a synchronized type
             must itself classify with the receiver tainted. *)
          let suffix = "_" ^ method_name in
          let candidate =
            List.find_opt
              (fun f ->
                (f.fname = method_name || String.ends_with ~suffix f.fname)
                &&
                match f.fparams with
                | (Some "self", self_ty) :: _ ->
                    self_ty = recv_ty
                    || is_synchronized_ty env.ctx self_ty
                       && is_synchronized_ty env.ctx recv_ty
                | _ -> false)
              env.fns
          in
          match candidate with
          | Some helper
            when is_synchronized_ty env.ctx recv_ty
                 && not (List.mem helper.fname env.visited) -> (
              if exposes env.ctx [] helper.fret then
                fail
                  ("it calls method `" ^ method_name
                 ^ "`, which returns a pointer, slice, or reference");
              match helper.fbody with
              | Some body ->
                  walk_block
                    {
                      env with
                      tainted = [ "self" ];
                      params = param_names helper;
                      visited = helper.fname :: env.visited;
                    }
                    body
              | None -> ())
          | _ -> ()))
  | Hir.Expr_closure _ ->
      reject_tainted_args "a closure";
      walk_expr env ~allow_taint:false callee;
      walk_plain ()
  | _ ->
      ignore kind;
      fail "it calls a function value the compiler cannot classify"
