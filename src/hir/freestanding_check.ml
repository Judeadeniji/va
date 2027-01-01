open Va_base
open Va_syntax

(* Freestanding enforcement (book ch.13, exercise 4): a freestanding
   build has no hosted runtime, so imports of hosted packages and uses
   of hosted members of otherwise-freestanding packages are errors
   naming the import or member. Runs on the pruned file, so a hosted
   import inside a target-dead branch (the platform-layer pattern)
   does not fire. *)

let hosted_imports = [ "os"; "fs"; "thread"; "process" ]

let hosted_members =
  [
    ("fmt", [ "print"; "println"; "eprint"; "eprintln" ]);
    ("io", [ "stdin"; "stdout"; "stderr" ]);
    ("time", [ "now_monotonic"; "now_wall" ]);
    ("mem.heap", [ "page"; "page_size"; "gpa" ]);
    ("backdrop", [ "with_deadline"; "with_timeout" ]);
  ]

let import_literal (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_intrinsic ({ name = "import"; _ }, [ arg ]) -> (
      match arg.edesc with
      | Ast.Expr_literal { lkind = Ast.Lit_string; ltext; _ } ->
          Some (String.sub ltext 1 (String.length ltext - 2))
      | _ -> None)
  | _ -> None

let check (file : Ast.file) : Diagnostic.t list =
  (* alias name -> dotted stdlib path, following const aliases:
     [const mem = @import("mem")] binds [mem], and
     [const heap = mem.heap] binds [mem.heap], so hosted members
     are caught under either spelling. *)
  let aliases = ref [] in
  let resolve name = List.assoc_opt name !aliases in
  let errors = ref [] in
  let report span msg =
    errors := Diagnostic.error ~code:"E0513" ~span msg :: !errors
  in
  (* The dotted stdlib path an expression names, when it is rooted
     at an import alias: [mem.heap.page], [heap.page] through a
     namespace alias, and the parenthesized field form. *)
  let rec dotted_path (e : Ast.expr) =
    match e.edesc with
    | Ast.Expr_name (head :: rest) -> (
        match resolve head.name with
        | Some prefix ->
            Some
              (String.split_on_char '.' prefix
              @ List.map (fun id -> id.Ast.name) rest)
        | None -> None)
    | Ast.Expr_field (base, member) ->
        Option.map (fun path -> path @ [ member.name ]) (dotted_path base)
    | _ -> None
  in
  let check_path span path =
    let rec go prefix = function
      | [] -> ()
      | member :: rest -> (
          let dotted = String.concat "." prefix in
          match List.assoc_opt dotted hosted_members with
          | Some members when List.mem member members ->
              report span
                (Printf.sprintf
                   "`%s.%s` needs a hosted runtime, so it cannot be used in a \
                    freestanding build. Drop `--freestanding`, or move this \
                    behind your platform layer"
                   dotted member)
          | _ -> go (prefix @ [ member ]) rest)
    in
    match path with [] -> () | head :: rest -> go [ head ] rest
  in
  let rec walk_expr (e : Ast.expr) =
    (match e.edesc with
    | Ast.Expr_name (_ :: _ :: _) | Ast.Expr_field _ -> (
        match dotted_path e with
        | Some path -> check_path e.espan path
        | None -> ())
    | _ -> ());
    match e.edesc with
    | Ast.Expr_literal _ | Ast.Expr_null | Ast.Expr_name _
    | Ast.Expr_dot_shorthand _ | Ast.Expr_type _ | Ast.Expr_unreachable
    | Ast.Expr_invalid ->
        ()
    | Ast.Expr_unary (_, a) | Ast.Expr_propagate a | Ast.Expr_unwrap_optional a
      ->
        walk_expr a
    | Ast.Expr_binary (_, a, b) | Ast.Expr_index (a, b) ->
        walk_expr a;
        walk_expr b
    | Ast.Expr_range (a, b, _) ->
        Option.iter walk_expr a;
        Option.iter walk_expr b
    | Ast.Expr_call (f, args) ->
        walk_expr f;
        List.iter (fun arg -> walk_expr arg.Ast.arg_expr) args
    | Ast.Expr_field (base, _) | Ast.Expr_tuple_index (base, _) ->
        walk_expr base
    | Ast.Expr_slice (base, lo, hi, _) ->
        walk_expr base;
        Option.iter walk_expr lo;
        Option.iter walk_expr hi
    | Ast.Expr_list items -> List.iter walk_expr items
    | Ast.Expr_vec (_, lanes) -> List.iter walk_expr lanes
    | Ast.Expr_record (_, fields) ->
        List.iter (fun (_, v) -> walk_expr v) fields
    | Ast.Expr_block block
    | Ast.Expr_unsafe block
    | Ast.Expr_comptime block
    | Ast.Expr_closure (_, block) ->
        walk_block block
    | Ast.Expr_if ife -> (
        walk_expr ife.if_cond;
        walk_block ife.if_then;
        match ife.if_else with
        | Some (Ast.Else_block block) -> walk_block block
        | Some (Ast.Else_if e) -> walk_expr e
        | None -> ())
    | Ast.Expr_switch (scrut, arms) ->
        walk_expr scrut;
        List.iter
          (fun arm ->
            Option.iter walk_expr arm.Ast.arm_guard;
            walk_block arm.arm_body)
          arms
    | Ast.Expr_while (_, cond, _, body) ->
        walk_expr cond;
        walk_block body
    | Ast.Expr_intrinsic (_, args) -> List.iter walk_expr args
    | Ast.Expr_asm (_, operands) ->
        List.iter (fun (operand, _) -> walk_expr operand) operands
  and walk_block block = List.iter walk_stmt block.Ast.bstmts
  and walk_stmt (stmt : Ast.stmt) =
    match stmt.sdesc with
    | Ast.Stmt_decl item -> walk_item item
    | Ast.Stmt_expr e | Ast.Stmt_defer e | Ast.Stmt_errdefer e -> walk_expr e
    | Ast.Stmt_assign (target, _, value) ->
        (match target with
        | Ast.Target_expr e -> walk_expr e
        | Ast.Target_pattern _ -> ());
        walk_expr value
    | Ast.Stmt_return e | Ast.Stmt_break (_, e) -> Option.iter walk_expr e
    | Ast.Stmt_continue _ | Ast.Stmt_invalid -> ()
    | Ast.Stmt_for (_, _, iterable, body) ->
        walk_expr iterable;
        walk_block body
  and walk_item (item : Ast.item) =
    match item.idesc with
    | Ast.Item_fn { fbody; _ } -> Option.iter walk_block fbody
    | Ast.Item_binding binding -> (
        match binding.binit with
        | Some init -> (
            match (binding.bpattern.pat_desc, import_literal init) with
            | Ast.Pat_name name, Some literal ->
                aliases := (name.name, literal) :: !aliases;
                if List.mem literal hosted_imports then
                  report init.espan
                    (Printf.sprintf
                       "import \"%s\" needs a hosted runtime, so it cannot be \
                        used in a freestanding build. Remove the import, or \
                        drop `--freestanding`"
                       literal)
            | Ast.Pat_name name, None -> (
                match dotted_path init with
                | Some path ->
                    check_path init.espan path;
                    aliases := (name.name, String.concat "." path) :: !aliases
                | None -> walk_expr init)
            | _ -> walk_expr init)
        | None -> ())
    | Ast.Item_test { test_body; _ } -> walk_block test_body
    | Ast.Item_comptime (_, e) -> walk_expr e
    | Ast.Item_struct _ | Ast.Item_enum _ | Ast.Item_type_alias _
    | Ast.Item_invalid ->
        ()
  in
  List.iter walk_item file.fitems;
  List.rev !errors
