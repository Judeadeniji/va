open Va_base
module Ast = Va_syntax.Ast

let is_builtin_import = function
  | {
      Ast.edesc =
        Ast.Expr_intrinsic
          ( { Ast.name = "import"; _ },
            [ { Ast.edesc = Ast.Expr_literal { Ast.ltext = text; _ }; _ } ] );
      _;
    } ->
      text = "\"builtin\""
  | _ -> false

let builtin_aliases (file : Ast.file) =
  List.filter_map
    (fun (item : Ast.item) ->
      match item.idesc with
      | Ast.Item_binding
          {
            bpattern = { Ast.pat_desc = Ast.Pat_name id; _ };
            binit = Some init;
            _;
          }
        when is_builtin_import init ->
          Some id.name
      | Ast.Item_fn _ | Ast.Item_struct _ | Ast.Item_enum _
      | Ast.Item_type_alias _ | Ast.Item_binding _ | Ast.Item_test _
      | Ast.Item_comptime _ | Ast.Item_invalid ->
          None)
    file.fitems

let member_value (target : Target.t) = function
  | "os" -> Some (Target.os_to_string target.os)
  | "arch" -> Some (Target.arch_to_string target.arch)
  | "endian" ->
      Some
        (match target.endian with
        | Target.Little -> "little"
        | Target.Big -> "big")
  | "abi" -> Some (Target.abi_to_string target.abi)
  | "optimize" -> Some (Target.optimize_to_string target.optimize)
  | "ptr_bits" -> Some (string_of_int target.ptr_bits)
  | "compiler_version" -> Some ("\"" ^ Target.compiler_version ^ "\"")
  | "target_name" -> Some ("\"" ^ Target.target_name target ^ "\"")
  | _ -> None

(* Valid compared values per member. A misspelled variant must not
   fold to false and vanish: the condition stays unpruned so type
   checking reports the spelling. *)
let valid_values = function
  | "os" ->
      Some [ "linux"; "macos"; "windows"; "freebsd"; "wasi"; "freestanding" ]
  | "arch" -> Some [ "x86_64"; "aarch64"; "riscv64"; "x86"; "arm"; "wasm32" ]
  | "abi" -> Some [ "gnu"; "musl"; "msvc"; "none" ]
  | "endian" -> Some [ "little"; "big" ]
  | "optimize" ->
      Some [ "debug"; "release_safe"; "release_fast"; "release_small" ]
  | _ -> None

let builtin_member ~aliases (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, member)
    when List.mem id.name aliases || id.name = "builtin" ->
      Some member.name
  | Ast.Expr_name [ id; member ]
    when List.mem id.name aliases || id.name = "builtin" ->
      Some member.name
  | _ -> None

let compared_value (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_dot_shorthand id -> Some id.name
  | Ast.Expr_name path -> (
      match List.rev path with last :: _ -> Some last.name | [] -> None)
  | Ast.Expr_literal { Ast.ltext = text; _ } -> Some text
  | Ast.Expr_field (_, id) -> Some id.name
  | _ -> None

let rec eval_condition (target : Target.t) ~aliases (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_binary (Ast.And, a, b) -> (
      match
        (eval_condition target ~aliases a, eval_condition target ~aliases b)
      with
      | Some x, Some y -> Some (x && y)
      | _ -> None)
  | Ast.Expr_binary (Ast.Or, a, b) -> (
      match
        (eval_condition target ~aliases a, eval_condition target ~aliases b)
      with
      | Some x, Some y -> Some (x || y)
      | _ -> None)
  | Ast.Expr_unary (Ast.Not, a) ->
      Option.map not (eval_condition target ~aliases a)
  | Ast.Expr_binary (((Ast.Eq | Ast.Not_eq) as op), a, b) -> (
      let attempt x y =
        match (builtin_member ~aliases x, compared_value y) with
        | Some member, Some value -> (
            match valid_values member with
            | Some values when not (List.mem value values) -> None
            | _ -> (
                match member_value target member with
                | Some actual ->
                    Some
                      (if op = Ast.Eq then actual = value else actual <> value)
                | None -> None))
        | _ -> None
      in
      match attempt a b with Some _ as r -> r | None -> attempt b a)
  | Ast.Expr_call
      ( {
          Ast.edesc =
            Ast.Expr_field
              ( {
                  Ast.edesc =
                    Ast.Expr_field
                      ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, os_id);
                  _;
                },
                is_unix_id );
          _;
        },
        [] )
    when (List.mem id.name aliases || id.name = "builtin")
         && os_id.name = "os"
         && is_unix_id.name = "is_unix" ->
      Some (Target.is_unix target.os)
  | Ast.Expr_literal { Ast.lkind = Ast.Lit_bool; ltext; _ } ->
      Some (ltext = "true")
  | _ -> None

let switch_value (target : Target.t) ~aliases (e : Ast.expr) =
  match builtin_member ~aliases e with
  | Some member -> member_value target member
  | None -> None

let arm_matches value (arm : Ast.arm) =
  let pattern_matches =
    match arm.arm_pat with
    | None -> Some true
    | Some { Ast.pat_desc = Ast.Pat_path path; _ } -> (
        match List.rev path with
        | last :: _ -> Some (last.name = value)
        | [] -> None)
    | Some { Ast.pat_desc = Ast.Pat_literal { Ast.ltext = text; _ }; _ } ->
        Some (text = value)
    | Some _ -> None
  in
  match (pattern_matches, arm.arm_guard) with
  | Some false, _ -> Some false
  | _, Some _ -> None
  | result, None -> result

let rec prune_expr (target : Target.t) ~aliases (e : Ast.expr) : Ast.expr =
  let prune = prune_expr target ~aliases in
  let desc =
    match e.edesc with
    | Ast.Expr_if ife -> (
        match eval_condition target ~aliases ife.if_cond with
        | Some true -> Ast.Expr_block (prune_block target ~aliases ife.if_then)
        | Some false -> (
            match ife.if_else with
            | None -> Ast.Expr_block { Ast.bstmts = []; bspan = e.espan }
            | Some (Ast.Else_block b) ->
                Ast.Expr_block (prune_block target ~aliases b)
            | Some (Ast.Else_if x) -> (prune x).edesc)
        | None ->
            Ast.Expr_if
              {
                ife with
                if_cond = prune ife.if_cond;
                if_then = prune_block target ~aliases ife.if_then;
                if_else =
                  Option.map
                    (function
                      | Ast.Else_block b ->
                          Ast.Else_block (prune_block target ~aliases b)
                      | Ast.Else_if x -> Ast.Else_if (prune x))
                    ife.if_else;
              })
    | Ast.Expr_switch (scrut, arms) -> (
        let arms_valid =
          match builtin_member ~aliases scrut with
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
        match
          if arms_valid then switch_value target ~aliases scrut else None
        with
        | Some value -> (
            let rec pick = function
              | [] -> None
              | arm :: rest -> (
                  match arm_matches value arm with
                  | Some true -> Some arm
                  | Some false -> pick rest
                  | None -> None)
            in
            match pick arms with
            | Some arm ->
                Ast.Expr_block (prune_block target ~aliases arm.arm_body)
            | None ->
                Ast.Expr_switch
                  (prune scrut, List.map (prune_arm target ~aliases) arms))
        | None ->
            Ast.Expr_switch
              (prune scrut, List.map (prune_arm target ~aliases) arms))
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
    | Ast.Expr_record (name, fs) ->
        Ast.Expr_record (name, List.map (fun (id, x) -> (id, prune x)) fs)
    | Ast.Expr_block b -> Ast.Expr_block (prune_block target ~aliases b)
    | Ast.Expr_while (label, cond, cap, body) ->
        Ast.Expr_while (label, prune cond, cap, prune_block target ~aliases body)
    | Ast.Expr_closure (sig_, body) ->
        Ast.Expr_closure (sig_, prune_block target ~aliases body)
    | Ast.Expr_intrinsic (id, args) ->
        Ast.Expr_intrinsic (id, List.map prune args)
    | Ast.Expr_unsafe b -> Ast.Expr_unsafe (prune_block target ~aliases b)
    | Ast.Expr_comptime b -> Ast.Expr_comptime (prune_block target ~aliases b)
    | Ast.Expr_asm (lit, ops) ->
        Ast.Expr_asm (lit, List.map (fun (x, id) -> (prune x, id)) ops)
  in
  { e with Ast.edesc = desc }

and prune_arm target ~aliases (arm : Ast.arm) : Ast.arm =
  {
    arm with
    Ast.arm_guard = Option.map (prune_expr target ~aliases) arm.arm_guard;
    arm_body = prune_block target ~aliases arm.arm_body;
  }

and prune_block (target : Target.t) ~aliases (b : Ast.block) : Ast.block =
  { b with Ast.bstmts = List.concat_map (prune_stmt target ~aliases) b.bstmts }

and prune_stmt (target : Target.t) ~aliases (s : Ast.stmt) : Ast.stmt list =
  let prune = prune_expr target ~aliases in
  let one desc = [ { s with Ast.sdesc = desc } ] in
  match s.sdesc with
  | Ast.Stmt_decl item ->
      List.map
        (fun item -> { s with Ast.sdesc = Ast.Stmt_decl item })
        (prune_item target ~aliases item)
  | Ast.Stmt_expr e -> one (Ast.Stmt_expr (prune e))
  | Ast.Stmt_assign (t, op, e) -> one (Ast.Stmt_assign (t, op, prune e))
  | Ast.Stmt_return e -> one (Ast.Stmt_return (Option.map prune e))
  | Ast.Stmt_break _ | Ast.Stmt_continue _ | Ast.Stmt_invalid -> [ s ]
  | Ast.Stmt_defer e -> one (Ast.Stmt_defer (prune e))
  | Ast.Stmt_errdefer e -> one (Ast.Stmt_errdefer (prune e))
  | Ast.Stmt_for (label, pat, it, body) ->
      one
        (Ast.Stmt_for (label, pat, prune it, prune_block target ~aliases body))

and prune_item (target : Target.t) ~aliases (item : Ast.item) : Ast.item list =
  let prune = prune_expr target ~aliases in
  let one desc = [ { item with Ast.idesc = desc } ] in
  match item.idesc with
  | Ast.Item_comptime (vis, e) -> (
      match e.edesc with
      | Ast.Expr_if ife -> (
          match eval_condition target ~aliases ife.if_cond with
          | Some true -> decls_of_block target ~aliases ife.if_then
          | Some false -> (
              match ife.if_else with
              | None -> []
              | Some (Ast.Else_block b) -> decls_of_block target ~aliases b
              | Some (Ast.Else_if x) ->
                  prune_item target ~aliases
                    { item with Ast.idesc = Ast.Item_comptime (vis, x) })
          | None -> one (Ast.Item_comptime (vis, prune e)))
      | _ -> one (Ast.Item_comptime (vis, prune e)))
  | Ast.Item_fn f ->
      one
        (Ast.Item_fn
           { f with fbody = Option.map (prune_block target ~aliases) f.fbody })
  | Ast.Item_binding b ->
      one (Ast.Item_binding { b with binit = Option.map prune b.binit })
  | Ast.Item_test t ->
      one
        (Ast.Item_test
           { t with test_body = prune_block target ~aliases t.test_body })
  | Ast.Item_struct _ | Ast.Item_enum _ | Ast.Item_type_alias _
  | Ast.Item_invalid ->
      [ item ]

and decls_of_block (target : Target.t) ~aliases (b : Ast.block) : Ast.item list
    =
  List.concat_map
    (fun (s : Ast.stmt) ->
      match s.sdesc with
      | Ast.Stmt_decl item -> prune_item target ~aliases item
      | Ast.Stmt_expr _ | Ast.Stmt_assign _ | Ast.Stmt_return _
      | Ast.Stmt_break _ | Ast.Stmt_continue _ | Ast.Stmt_defer _
      | Ast.Stmt_errdefer _ | Ast.Stmt_for _ | Ast.Stmt_invalid ->
          [])
    b.bstmts

let prune_file (target : Target.t) (file : Ast.file) : Ast.file =
  let aliases = builtin_aliases file in
  {
    file with
    Ast.fitems = List.concat_map (prune_item target ~aliases) file.fitems;
  }
