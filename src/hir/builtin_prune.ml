open Va_base
module Ast = Va_syntax.Ast
module E = Builtin_prune_eval

type tri = E.tri = TTrue | TFalse | TUnknown
type mode = E.mode = Target_only | Full
type env = E.env

let empty_env = E.empty_env
let builtin_aliases = E.builtin_aliases
let env_of_file = E.env_of_file
let shadow = E.shadow
let pattern_names = E.pattern_names
let param_names = E.param_names
let const_of_item = E.const_of_item
let helper_of_item = E.helper_of_item
let resolve = E.resolve
let builtin_member = E.builtin_member
let valid_values = E.valid_values
let normalize_literal = E.normalize_literal
let scalar = E.scalar
let eval_cond = E.eval_cond
let eval_condition = E.eval_condition

let discard_stmt span (e : Ast.expr) : Ast.stmt =
  {
    Ast.sdesc =
      Ast.Stmt_assign
        ( Ast.Target_pattern { Ast.pat_desc = Ast.Pat_wildcard; pat_span = span },
          Ast.Assign,
          e );
    sspan = span;
    sdocs = [];
  }

let expr_stmt (e : Ast.expr) : Ast.stmt =
  { Ast.sdesc = Ast.Stmt_expr e; sspan = e.espan; sdocs = [] }

let block_expr span stmts : Ast.expr =
  {
    Ast.edesc = Ast.Expr_block { Ast.bstmts = stmts; bspan = span };
    espan = span;
  }

let bool_literal span value : Ast.expr =
  {
    Ast.edesc =
      Ast.Expr_literal
        {
          Ast.lkind = Ast.Lit_bool;
          ltext = (if value then "true" else "false");
          lspan = span;
        };
    espan = span;
  }

let rec prune_e target env (e : Ast.expr) : Ast.expr =
  let prune = prune_e target env in
  let desc =
    match e.edesc with
    | Ast.Expr_if ife when ife.if_capture = None && not env.E.in_comptime -> (
        let target_tri = eval_cond target env Target_only 32 ife.if_cond in
        let full_tri = eval_cond target env Full 32 ife.if_cond in
        let then_expr () =
          {
            Ast.edesc = Ast.Expr_block (prune_b target env ife.if_then);
            espan = e.espan;
          }
        in
        let else_expr () =
          match ife.if_else with
          | None -> block_expr e.espan []
          | Some (Ast.Else_block b) ->
              {
                Ast.edesc = Ast.Expr_block (prune_b target env b);
                espan = e.espan;
              }
          | Some (Ast.Else_if x) -> prune x
        in
        match target_tri with
        | TTrue ->
            (block_expr e.espan
               [
                 discard_stmt e.espan (prune ife.if_cond);
                 expr_stmt (then_expr ());
               ])
              .edesc
        | TFalse ->
            (block_expr e.espan
               [
                 discard_stmt e.espan (prune ife.if_cond);
                 expr_stmt (else_expr ());
               ])
              .edesc
        | TUnknown -> (
            match full_tri with
            | TTrue | TFalse ->
                let literal_if =
                  {
                    e with
                    Ast.edesc =
                      Ast.Expr_if
                        {
                          ife with
                          if_cond =
                            bool_literal ife.if_cond.espan (full_tri = TTrue);
                          if_then = prune_b target env ife.if_then;
                          if_else =
                            Option.map
                              (function
                                | Ast.Else_block b ->
                                    Ast.Else_block (prune_b target env b)
                                | Ast.Else_if x -> Ast.Else_if (prune x))
                              ife.if_else;
                        };
                  }
                in
                (block_expr e.espan
                   [
                     discard_stmt e.espan (prune ife.if_cond);
                     expr_stmt literal_if;
                   ])
                  .edesc
            | TUnknown ->
                Ast.Expr_if
                  {
                    ife with
                    if_cond = prune ife.if_cond;
                    if_then = prune_b target env ife.if_then;
                    if_else =
                      Option.map
                        (function
                          | Ast.Else_block b ->
                              Ast.Else_block (prune_b target env b)
                          | Ast.Else_if x -> Ast.Else_if (prune x))
                        ife.if_else;
                  }))
    | Ast.Expr_switch (scrut, arms) -> prune_switch target env e scrut arms
    | Ast.Expr_while (label, cond, None, body) when not env.E.in_comptime -> (
        match eval_cond target env Target_only 32 cond with
        | TFalse ->
            (block_expr e.espan [ discard_stmt e.espan (prune cond) ]).edesc
        | TTrue | TUnknown -> (
            match eval_cond target env Full 32 cond with
            | TFalse ->
                (block_expr e.espan
                   [
                     discard_stmt e.espan (prune cond);
                     expr_stmt
                       {
                         e with
                         Ast.edesc =
                           Ast.Expr_while
                             ( label,
                               bool_literal cond.espan false,
                               None,
                               prune_b target env body );
                       };
                   ])
                  .edesc
            | TTrue | TUnknown ->
                Ast.Expr_while (label, prune cond, None, prune_b target env body)
            ))
    | Ast.Expr_literal _ | Ast.Expr_null | Ast.Expr_name _
    | Ast.Expr_dot_shorthand _ | Ast.Expr_unreachable | Ast.Expr_invalid
    | Ast.Expr_type _ ->
        e.edesc
    | Ast.Expr_unary (op, x) -> Ast.Expr_unary (op, prune x)
    | Ast.Expr_binary (op, a, b) -> Ast.Expr_binary (op, prune a, prune b)
    | Ast.Expr_range (a, b, incl) ->
        Ast.Expr_range (Option.map prune a, Option.map prune b, incl)
    | Ast.Expr_call (f, args) ->
        Ast.Expr_call
          ( prune f,
            List.map
              (fun (a : Ast.arg) -> { a with Ast.arg_expr = prune a.arg_expr })
              args )
    | Ast.Expr_field (x, id) -> Ast.Expr_field (prune x, id)
    | Ast.Expr_tuple_index (x, i) -> Ast.Expr_tuple_index (prune x, i)
    | Ast.Expr_index (x, i) -> Ast.Expr_index (prune x, prune i)
    | Ast.Expr_slice (x, a, b, incl) ->
        Ast.Expr_slice (prune x, Option.map prune a, Option.map prune b, incl)
    | Ast.Expr_propagate x -> Ast.Expr_propagate (prune x)
    | Ast.Expr_unwrap_optional x -> Ast.Expr_unwrap_optional (prune x)
    | Ast.Expr_list xs -> Ast.Expr_list (List.map prune xs)
    | Ast.Expr_vec (elem_ty, lanes) ->
        Ast.Expr_vec (elem_ty, List.map prune lanes)
    | Ast.Expr_record (name, fs) ->
        Ast.Expr_record (name, List.map (fun (id, x) -> (id, prune x)) fs)
    | Ast.Expr_block b -> Ast.Expr_block (prune_b target env b)
    | Ast.Expr_if ife ->
        Ast.Expr_if
          {
            ife with
            if_cond = prune ife.if_cond;
            if_then =
              prune_b target
                (match ife.if_capture with
                | Some id -> shadow env [ id.name ]
                | None -> env)
                ife.if_then;
            if_else =
              Option.map
                (function
                  | Ast.Else_block b -> Ast.Else_block (prune_b target env b)
                  | Ast.Else_if x -> Ast.Else_if (prune x))
                ife.if_else;
          }
    | Ast.Expr_while (label, cond, cap, body) ->
        Ast.Expr_while
          ( label,
            prune cond,
            cap,
            prune_b target
              (match cap with Some id -> shadow env [ id.name ] | None -> env)
              body )
    | Ast.Expr_closure (sig_, body) ->
        Ast.Expr_closure
          (sig_, prune_b target (shadow env (param_names sig_)) body)
    | Ast.Expr_intrinsic (id, args) ->
        Ast.Expr_intrinsic (id, List.map prune args)
    | Ast.Expr_unsafe b -> Ast.Expr_unsafe (prune_b target env b)
    | Ast.Expr_comptime b ->
        Ast.Expr_comptime (prune_b target { env with E.in_comptime = true } b)
    | Ast.Expr_asm (lit, ops) ->
        Ast.Expr_asm (lit, List.map (fun (x, id) -> (prune x, id)) ops)
  in
  { e with Ast.edesc = desc }

and prune_switch target env (e : Ast.expr) scrut arms =
  let prune = prune_e target env in
  let labels_valid =
    match builtin_member env 32 scrut with
    | Some member -> (
        match valid_values member with
        | Some values ->
            List.for_all
              (fun (arm : Ast.arm) ->
                match arm.arm_pat with
                | None -> true
                | Some { Ast.pat_desc = Ast.Pat_path path; _ } -> (
                    match List.rev path with
                    | last :: _ -> List.mem last.name values
                    | [] -> false)
                | Some _ -> true)
              arms
        | None -> true)
    | None -> true
  in
  let arm_label (arm : Ast.arm) =
    match arm.arm_pat with
    | None -> Some None
    | Some { Ast.pat_desc = Ast.Pat_wildcard; _ } -> Some None
    | Some { Ast.pat_desc = Ast.Pat_name _; _ } -> Some None
    | Some { Ast.pat_desc = Ast.Pat_path path; _ } -> (
        match List.rev path with
        | last :: _ -> Some (Some last.name)
        | [] -> None)
    | Some { Ast.pat_desc = Ast.Pat_literal lit; _ } ->
        Some (Some (E.normalize_literal lit))
    | Some _ -> None
  in
  let target_value =
    match scalar target env Target_only 32 scrut with
    | Some (value, true) -> Some value
    | _ -> None
  in
  let matches value (arm : Ast.arm) =
    match arm_label arm with
    | Some None -> Some true
    | Some (Some label) -> Some (label = value)
    | None -> None
  in
  let prune_arm_body (arm : Ast.arm) =
    let names =
      (match arm.arm_pat with Some p -> pattern_names p | None -> [])
      @ List.map (fun (id : Ast.ident) -> id.name) arm.arm_payload
    in
    {
      arm with
      Ast.arm_guard = Option.map prune arm.arm_guard;
      arm_body = prune_b target (shadow env names) arm.arm_body;
    }
  in
  let unreachable_body (arm : Ast.arm) =
    {
      arm with
      Ast.arm_guard = Option.map prune arm.arm_guard;
      arm_body =
        {
          Ast.bstmts =
            [
              expr_stmt
                { Ast.edesc = Ast.Expr_unreachable; espan = arm.arm_span };
            ];
          bspan = arm.arm_body.bspan;
        };
    }
  in
  if env.E.in_comptime || not labels_valid then
    Ast.Expr_switch (prune scrut, List.map prune_arm_body arms)
  else
    match target_value with
    | Some value -> (
        let rec pick = function
          | [] -> None
          | arm :: rest -> (
              match (matches value arm, arm.arm_guard) with
              | Some true, None -> Some arm
              | Some false, None -> pick rest
              | _ -> None)
        in
        match pick arms with
        | Some arm ->
            (block_expr e.espan
               [
                 discard_stmt e.espan (prune scrut);
                 expr_stmt
                   {
                     Ast.edesc = Ast.Expr_block (prune_arm_body arm).arm_body;
                     espan = e.espan;
                   };
               ])
              .edesc
        | None ->
            let rec go taken = function
              | [] -> []
              | arm :: rest -> (
                  if taken then unreachable_body arm :: go true rest
                  else
                    match matches value arm with
                    | Some false -> unreachable_body arm :: go false rest
                    | Some true when arm.arm_guard = None ->
                        prune_arm_body arm :: go true rest
                    | _ -> prune_arm_body arm :: go false rest)
            in
            Ast.Expr_switch (prune scrut, go false arms))
    | None -> (
        (* Full-known scrutinees (optimize, constant flags) keep every
           arm body for checking; MIR folding removes the dead arms.
           Substitute the resolved scrutinee so MIR can see the known
           value, discarding the original for checking. *)
        match scalar target env Full 32 scrut with
        | Some _ ->
            (block_expr e.espan
               [
                 discard_stmt e.espan (prune scrut);
                 expr_stmt
                   {
                     e with
                     Ast.edesc =
                       Ast.Expr_switch
                         ( prune (resolve env 32 scrut),
                           List.map prune_arm_body arms );
                   };
               ])
              .edesc
        | None -> Ast.Expr_switch (prune scrut, List.map prune_arm_body arms))

and prune_b target env (b : Ast.block) : Ast.block =
  let rec go env = function
    | [] -> []
    | s :: rest ->
        let stmts, env' = prune_s target env s in
        stmts @ go env' rest
  in
  { b with Ast.bstmts = go env b.bstmts }

and prune_s target env (s : Ast.stmt) : Ast.stmt list * env =
  let prune = prune_e target env in
  let one desc = ([ { s with Ast.sdesc = desc } ], env) in
  match s.sdesc with
  | Ast.Stmt_decl item ->
      let items = prune_i target env item in
      let env' =
        List.fold_left
          (fun env item ->
            let env =
              match const_of_item item with
              | Some (name, init) ->
                  { env with E.consts = (name, init) :: env.E.consts }
              | None -> env
            in
            match helper_of_item item with
            | Some (name, helper) ->
                { env with E.helpers = (name, helper) :: env.E.helpers }
            | None -> env)
          env items
      in
      ( List.map (fun item -> { s with Ast.sdesc = Ast.Stmt_decl item }) items,
        env' )
  | Ast.Stmt_expr e -> one (Ast.Stmt_expr (prune e))
  | Ast.Stmt_assign (t, op, e) ->
      let env' =
        match t with
        | Ast.Target_expr { Ast.edesc = Ast.Expr_name [ id ]; _ } ->
            shadow env [ id.name ]
        | _ -> env
      in
      ([ { s with Ast.sdesc = Ast.Stmt_assign (t, op, prune e) } ], env')
  | Ast.Stmt_return e -> one (Ast.Stmt_return (Option.map prune e))
  | Ast.Stmt_break _ | Ast.Stmt_continue _ | Ast.Stmt_invalid -> ([ s ], env)
  | Ast.Stmt_defer e -> one (Ast.Stmt_defer (prune e))
  | Ast.Stmt_errdefer e -> one (Ast.Stmt_errdefer (prune e))
  | Ast.Stmt_for (label, pat, it, body) ->
      one
        (Ast.Stmt_for
           ( label,
             pat,
             prune it,
             prune_b target (shadow env (pattern_names pat)) body ))

and keep_top_if target env (e : Ast.expr) : Ast.expr =
  match e.edesc with
  | Ast.Expr_if ife ->
      {
        e with
        Ast.edesc =
          Ast.Expr_if
            {
              ife with
              if_cond = prune_e target env ife.if_cond;
              if_then = prune_b target env ife.if_then;
              if_else =
                Option.map
                  (function
                    | Ast.Else_block b -> Ast.Else_block (prune_b target env b)
                    | Ast.Else_if x -> Ast.Else_if (keep_top_if target env x))
                  ife.if_else;
            };
      }
  | _ -> prune_e target env e

and block_has_non_decl (b : Ast.block) =
  List.exists
    (fun (s : Ast.stmt) ->
      match s.sdesc with Ast.Stmt_decl _ -> false | _ -> true)
    b.bstmts

and prune_i target env (item : Ast.item) : Ast.item list =
  let prune = prune_e target env in
  let one desc = [ { item with Ast.idesc = desc } ] in
  match item.idesc with
  | Ast.Item_comptime (vis, e) -> (
      match e.edesc with
      | Ast.Expr_if ife when ife.if_capture = None && not env.E.in_comptime -> (
          match eval_cond target env Target_only 32 ife.if_cond with
          | TTrue ->
              if block_has_non_decl ife.if_then then
                (* Keep the taken branch as a constant-true top-level
                   [if] so the type checker rejects non-declaration
                   statements plainly instead of pruning dropping
                   them silently. The dead else branch is dropped. *)
                one
                  (Ast.Item_comptime
                     ( vis,
                       {
                         e with
                         Ast.edesc =
                           Ast.Expr_if
                             {
                               ife with
                               if_cond = bool_literal e.espan true;
                               if_then = prune_b target env ife.if_then;
                               if_else = None;
                             };
                       } ))
              else decls_of_block target env ife.if_then
          | TFalse -> (
              match ife.if_else with
              | None -> []
              | Some (Ast.Else_block b) ->
                  if block_has_non_decl b then
                    one
                      (Ast.Item_comptime
                         ( vis,
                           {
                             e with
                             Ast.edesc =
                               Ast.Expr_if
                                 {
                                   ife with
                                   if_cond = bool_literal e.espan false;
                                   if_then = { b with Ast.bstmts = [] };
                                   if_else =
                                     Some
                                       (Ast.Else_block (prune_b target env b));
                                 };
                           } ))
                  else decls_of_block target env b
              | Some (Ast.Else_if x) ->
                  prune_i target env
                    { item with Ast.idesc = Ast.Item_comptime (vis, x) })
          | TUnknown ->
              (* Keep the [if] shape for the type checker's splice;
                 pruning it as an expression would hide it. *)
              one
                (Ast.Item_comptime
                   ( vis,
                     {
                       e with
                       Ast.edesc =
                         Ast.Expr_if
                           {
                             ife with
                             if_cond = prune ife.if_cond;
                             if_then = prune_b target env ife.if_then;
                             if_else =
                               Option.map
                                 (function
                                   | Ast.Else_block b ->
                                       Ast.Else_block (prune_b target env b)
                                   | Ast.Else_if x ->
                                       Ast.Else_if (keep_top_if target env x))
                                 ife.if_else;
                           };
                     } )))
      | _ -> one (Ast.Item_comptime (vis, prune e)))
  | Ast.Item_fn f ->
      one
        (Ast.Item_fn
           {
             f with
             fbody =
               Option.map
                 (prune_b target (shadow env (param_names f.fsig)))
                 f.fbody;
           })
  | Ast.Item_binding b ->
      let env =
        match b.bkind with
        | Ast.Bind_comptime_const -> { env with E.in_comptime = true }
        | Ast.Bind_const | Ast.Bind_var -> env
      in
      one
        (Ast.Item_binding
           { b with binit = Option.map (prune_e target env) b.binit })
  | Ast.Item_test t ->
      one (Ast.Item_test { t with test_body = prune_b target env t.test_body })
  | Ast.Item_struct _ | Ast.Item_enum _ | Ast.Item_type_alias _
  | Ast.Item_invalid ->
      [ item ]

and decls_of_block target env (b : Ast.block) : Ast.item list =
  List.concat_map
    (fun (s : Ast.stmt) ->
      match s.sdesc with
      | Ast.Stmt_decl item -> prune_i target env item
      | Ast.Stmt_expr _ | Ast.Stmt_assign _ | Ast.Stmt_return _
      | Ast.Stmt_break _ | Ast.Stmt_continue _ | Ast.Stmt_defer _
      | Ast.Stmt_errdefer _ | Ast.Stmt_for _ | Ast.Stmt_invalid ->
          [])
    b.bstmts

let prune_expr target ~aliases e = prune_e target { empty_env with E.aliases } e

let prune_item target ~aliases item =
  prune_i target { empty_env with E.aliases } item

let prune_file (target : Target.t) (file : Ast.file) : Ast.file =
  let env = env_of_file file in
  { file with Ast.fitems = List.concat_map (prune_i target env) file.fitems }

let eval_full_condition (target : Target.t) (file : Ast.file) (e : Ast.expr) =
  match eval_cond target (env_of_file file) Full 32 e with
  | TTrue -> Some true
  | TFalse -> Some false
  | TUnknown -> None
