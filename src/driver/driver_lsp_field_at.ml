module A = Va_syntax.Ast

(* Field and argument names at a cursor, from the recovered AST.

   A record literal field name ([Point { x: 1 }]), a named argument
   ([add(a: 1)]), an enum payload field ([Shape.Rect(w: 2.0)]), a
   record pattern field ([case Point { x: px }]), and the field name
   in [@offset_of(Point, x)] are not value uses, so the dotted-chain
   resolver cannot see them: the word stands alone, with no receiver
   in front of it. This walk finds which of those positions the
   cursor is on and reports the type path or callee chain that owns
   the name, for Driver_lsp_resolve to turn into a declaration. *)

type context =
  | Record_field of string list * string
      (** Type path and field name: [Point { x: 1 }]. *)
  | Named_arg of string list * string
      (** Callee chain and argument name: [helper.add(a: 1)],
          [Shape.Rect(w: 2.0)], [p.sum(x: 1)]. *)
  | Pattern_field of string list * string
      (** Type path and field name: [case Point { x: px }]. *)
  | Shorthand of string list option
      (** Dot shorthand variant, with the expected type path when a binding
          annotation or return type supplies one. *)
  | Shorthand_field of string list option * string * string
      (** Payload field name of a shorthand variant constructor:
          [.Circle(radius: 1.0)]. Carries the expected type path, the variant
          name, and the field name. *)

let contains (span : Va_base.Span.t) offset =
  span.start_off <= offset && offset < span.end_off

let first_some options = List.find_map (fun option -> option) options

(* The enum a shorthand variant is expected to belong to, from a
   written type. An error union [i32 | ParseError] expects its error
   enum last; a merged set keeps the last member, and the caller's
   unique-variant fallback covers the rest. *)
let expected_enum_path (ty : A.ty) =
  match ty.tdesc with
  | A.Ty_union members ->
      List.rev members
      |> List.find_map (fun member -> Driver_lsp_decls.type_path member)
  | _ -> Driver_lsp_decls.type_path ty

let field_name_at target text offset =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let rec pattern (pat : A.pattern) =
    match pat.pat_desc with
    | A.Pat_record (ids, fields) ->
        first_some
          (List.map
             (fun ((field : A.ident), sub) ->
               match sub with
               | Some sub when contains field.nspan offset ->
                   Some
                     (Pattern_field
                        (List.map (fun (i : A.ident) -> i.name) ids, field.name))
               | Some sub -> pattern sub
               | None -> None)
             fields)
    | A.Pat_tuple pats -> first_some (List.map pattern pats)
    | A.Pat_wildcard | A.Pat_name _ | A.Pat_literal _ | A.Pat_range _
    | A.Pat_path _ | A.Pat_type _ | A.Pat_invalid ->
        None
  in
  let rec expr ~expected (e : A.expr) =
    match e.edesc with
    | A.Expr_record (ids, fields) -> (
        let type_path =
          match ids with
          | Some ids -> Some (List.map (fun (i : A.ident) -> i.name) ids)
          | None -> expected
        in
        match
          List.find_opt
            (fun ((field : A.ident), _) -> contains field.nspan offset)
            fields
        with
        | Some (field, _) ->
            Option.map (fun path -> Record_field (path, field.name)) type_path
        | None ->
            first_some
              (List.map (fun (_, value) -> expr ~expected:None value) fields))
    | A.Expr_call (callee, args) -> (
        match
          List.find_map
            (fun (arg : A.arg) ->
              match arg.arg_name with
              | Some name when contains name.nspan offset -> (
                  match callee.edesc with
                  | A.Expr_dot_shorthand variant ->
                      Some (Shorthand_field (expected, variant.name, name.name))
                  | _ ->
                      Option.map
                        (fun chain -> Named_arg (chain, name.name))
                        (Driver_lsp_decls.chain_of_expr callee))
              | _ -> None)
            args
        with
        | Some _ as found -> found
        | None ->
            first_some
              (expr ~expected callee
              :: List.map
                   (fun (arg : A.arg) -> expr ~expected:None arg.arg_expr)
                   args))
    | A.Expr_intrinsic ({ A.name = "offset_of"; _ }, [ ty_arg; field_arg ]) -> (
        match (ty_arg.edesc, field_arg.edesc) with
        | A.Expr_type ty, A.Expr_name [ field ] when contains field.nspan offset
          ->
            Option.map
              (fun path -> Pattern_field (path, field.name))
              (Driver_lsp_decls.type_path ty)
        | _ -> None)
    | A.Expr_dot_shorthand id ->
        if contains id.nspan offset then Some (Shorthand expected) else None
    | A.Expr_literal _ | A.Expr_null | A.Expr_name _ | A.Expr_type _
    | A.Expr_unreachable | A.Expr_invalid ->
        None
    | A.Expr_unary (_, inner)
    | A.Expr_propagate inner
    | A.Expr_unwrap_optional inner
    | A.Expr_field (inner, _)
    | A.Expr_tuple_index (inner, _) ->
        expr ~expected:None inner
    | A.Expr_binary (_, a, b) | A.Expr_index (a, b) ->
        first_some [ expr ~expected:None a; expr ~expected:None b ]
    | A.Expr_range (a, b, _) ->
        first_some
          [
            Option.bind a (expr ~expected:None);
            Option.bind b (expr ~expected:None);
          ]
    | A.Expr_slice (a, lo, hi, _) ->
        first_some
          [
            expr ~expected:None a;
            Option.bind lo (expr ~expected:None);
            Option.bind hi (expr ~expected:None);
          ]
    | A.Expr_list elems | A.Expr_vec (_, elems) ->
        first_some (List.map (expr ~expected:None) elems)
    | A.Expr_block block | A.Expr_unsafe block | A.Expr_comptime block ->
        block_expr ~ret:expected block
    | A.Expr_if if_ ->
        first_some
          [
            expr ~expected:None if_.if_cond;
            block_expr ~ret:expected if_.if_then;
            (match if_.if_else with
            | None -> None
            | Some (A.Else_block block) -> block_expr ~ret:expected block
            | Some (A.Else_if inner) -> expr ~expected inner);
          ]
    | A.Expr_switch (scrutinee, arms) ->
        first_some
          (expr ~expected:None scrutinee
          :: List.map
               (fun (arm : A.arm) ->
                 first_some
                   [
                     Option.bind arm.arm_pat pattern;
                     Option.bind arm.arm_guard (expr ~expected:None);
                     block_expr ~ret:expected arm.arm_body;
                   ])
               arms)
    | A.Expr_while (_, cond, _, body) ->
        first_some [ expr ~expected:None cond; block_expr ~ret:expected body ]
    | A.Expr_closure (sig_, body) ->
        block_expr ~ret:(Option.bind sig_.ret expected_enum_path) body
    | A.Expr_intrinsic (_, args) ->
        first_some (List.map (expr ~expected:None) args)
    | A.Expr_asm (_, operands) ->
        first_some (List.map (fun (v, _) -> expr ~expected:None v) operands)
  and block_expr ~ret (block : A.block) =
    first_some (List.map (stmt ~ret) block.bstmts)
  and stmt ~ret (stmt : A.stmt) =
    match stmt.sdesc with
    | A.Stmt_decl item -> item_expr item
    | A.Stmt_expr e | A.Stmt_defer e | A.Stmt_errdefer e ->
        expr ~expected:None e
    | A.Stmt_assign (_, _, e) -> expr ~expected:None e
    | A.Stmt_return e | A.Stmt_break (_, e) ->
        Option.bind e (expr ~expected:ret)
    | A.Stmt_continue _ | A.Stmt_invalid -> None
    | A.Stmt_for (_, pat, iterable, body) ->
        first_some
          [ pattern pat; expr ~expected:None iterable; block_expr ~ret body ]
  and item_expr (item : A.item) =
    match item.idesc with
    | A.Item_fn f ->
        Option.bind f.fbody
          (block_expr ~ret:(Option.bind f.fsig.ret expected_enum_path))
    | A.Item_binding b ->
        first_some
          [
            pattern b.bpattern;
            Option.bind b.binit
              (expr ~expected:(Option.bind b.bty expected_enum_path));
          ]
    | A.Item_test t -> block_expr ~ret:None t.test_body
    | A.Item_comptime (_, e) -> expr ~expected:None e
    | A.Item_struct _ | A.Item_enum _ | A.Item_type_alias _ | A.Item_invalid ->
        None
  in
  first_some (List.map item_expr file.fitems)
