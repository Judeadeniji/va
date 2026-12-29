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
    ("heap", [ "page"; "page_size"; "gpa" ]);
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
  (* alias name -> stdlib package literal, following const aliases. *)
  let aliases = ref [] in
  let rec resolve name =
    match List.assoc_opt name !aliases with
    | Some pkg -> Some pkg
    | None -> None
  in
  let errors = ref [] in
  let report span msg =
    errors := Diagnostic.error ~code:"E0513" ~span msg :: !errors
  in
  let rec walk_expr (e : Ast.expr) =
    (match e.edesc with
    | Ast.Expr_name (head :: member :: _) -> (
        match resolve head.name with
        | Some pkg -> (
            match List.assoc_opt pkg hosted_members with
            | Some members when List.mem member.name members ->
                report e.espan
                  (Printf.sprintf
                     "`%s.%s` needs a hosted runtime, so it cannot be used in \
                      a freestanding build. Format into a buffer instead (for \
                      example `fmt.format_i64`), or drop `--freestanding`"
                     pkg member.name)
            | _ -> ())
        | None -> ())
    | Ast.Expr_field (base, member) -> (
        match base.edesc with
        | Ast.Expr_name [ head ] -> (
            match resolve head.name with
            | Some pkg -> (
                match List.assoc_opt pkg hosted_members with
                | Some members when List.mem member.name members ->
                    report e.espan
                      (Printf.sprintf
                         "`%s.%s` needs a hosted runtime, so it cannot be used \
                          in a freestanding build. Drop `--freestanding`, or \
                          move this behind your platform layer"
                         pkg member.name)
                | _ -> ())
            | None -> ())
        | _ -> ())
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
                match init.edesc with
                | Ast.Expr_name [ head ] -> (
                    match resolve head.name with
                    | Some pkg -> aliases := (name.name, pkg) :: !aliases
                    | None -> ())
                | _ -> walk_expr init)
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
