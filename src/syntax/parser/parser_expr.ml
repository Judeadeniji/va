open Va_base
module S = Parser_state

let mk desc span = { Ast.edesc = desc; espan = span }

let literal_of tok kind =
  {
    Ast.lkind = Parser_type.literal_kind kind;
    ltext = tok.Token.lexeme;
    lspan = tok.Token.span;
  }

(* Does the [{] at lookahead offset [n] open record fields [{ x: 1 }] or
   shorthand [{ x, y }], rather than a block? *)
let record_like st n =
  match S.peek_n_kind st (n + 1) with
  | Token.Ident -> (
      match S.peek_n_kind st (n + 2) with
      | Token.Punct Token.Colon ->
          (* { x: i32 = 42 } is a block with an annotated binding,
             not a record literal. *)
          not
            (match S.peek_n_kind st (n + 4) with
            | Token.Punct Token.Eq -> true
            | _ -> false)
      | Token.Punct (Token.Comma | Token.RBrace) -> true
      | _ -> false)
  | _ -> false

(* Type comparison operands: [T == i32], [T == []u8], [*i32 == T].
   A name is type-shaped when it is a primitive type name or starts
   uppercase (the convention for types and type parameters). Composite
   type syntax after [==]/[!=] is only read as a type when the left
   side is already type-shaped, so ordinary value comparisons such as
   [xs == [1, 2]] and [x == *p] keep their meaning. Full type syntax
   on either side is always available through [@type_eq]. *)
let primitive_type_name name =
  List.mem name
    [
      "i8";
      "i16";
      "i32";
      "i64";
      "isize";
      "u8";
      "u16";
      "u32";
      "u64";
      "usize";
      "f32";
      "f64";
      "bool";
      "char";
      "str";
      "void";
      "type";
    ]

let type_shaped_name name =
  primitive_type_name name
  || (String.length name > 0 && name.[0] >= 'A' && name.[0] <= 'Z')

let rec type_shaped_expr (e : Ast.expr) =
  match e.Ast.edesc with
  | Ast.Expr_type _ -> true
  | Ast.Expr_name [ id ] -> type_shaped_name id.Ast.name
  | Ast.Expr_name path -> (
      match List.rev path with
      | last :: _ -> type_shaped_name last.Ast.name
      | [] -> false)
  | Ast.Expr_field (_, field) -> type_shaped_name field.Ast.name
  | Ast.Expr_call (callee, _) -> type_shaped_expr callee
  | Ast.Expr_unary (Ast.Deref, inner) -> type_shaped_expr inner
  | _ -> false

(* [*i32 == T]: the left side was parsed as a dereference. When the
   operand is type-shaped, read the chain as a pointer type instead. *)
let rec pointer_type_of_deref (e : Ast.expr) : Ast.expr option =
  match e.Ast.edesc with
  | Ast.Expr_unary (Ast.Deref, inner) -> (
      let inner_ty =
        match inner.Ast.edesc with
        | Ast.Expr_type ty -> Some ty
        | Ast.Expr_name path when type_shaped_expr inner ->
            Some { Ast.tdesc = Ast.Ty_name path; tspan = inner.Ast.espan }
        | _ -> (
            match pointer_type_of_deref inner with
            | Some { Ast.edesc = Ast.Expr_type ty; _ } -> Some ty
            | _ -> None)
      in
      match inner_ty with
      | Some ty ->
          Some
            (mk
               (Ast.Expr_type
                  { Ast.tdesc = Ast.Ty_pointer ty; tspan = e.Ast.espan })
               e.Ast.espan)
      | None -> None)
  | _ -> None

let rhs_starts_type st =
  match S.peek_kind st with
  | Token.Punct Token.Question -> true
  | Token.Keyword (Token.Fn | Token.Struct) -> true
  | Token.Punct Token.Star -> (
      (* [*i32], [**i32], [*[]u8], [*?i32] are types; [*p] is a
         dereference of a value. *)
      match S.peek2_kind st with
      | Token.Punct (Token.Star | Token.Question | Token.LBracket) -> true
      | Token.Ident -> type_shaped_name (S.peek_at st 1).Token.lexeme
      | _ -> false)
  | Token.Punct Token.LBracket -> (
      (* [[]u8], [[4]i32], [[*]u8] are types; [[1, 2]] is a list. *)
      match S.peek2_kind st with
      | Token.Punct Token.RBracket -> true
      | Token.Punct Token.Star ->
          S.peek_n_kind st 2 = Token.Punct Token.RBracket
      | Token.Literal Token.Int ->
          S.peek_n_kind st 2 = Token.Punct Token.RBracket
      | _ -> false)
  | _ -> false

let rec parse_expr ps st min_bp =
  let lhs = parse_unary ps st in
  parse_binary ps st min_bp lhs

and parse_binary ps st min_bp lhs =
  match binary_op st with
  | None -> lhs
  | Some (op, bp, assoc) ->
      if bp < min_bp then lhs
      else (
        ignore (S.advance st);
        S.skip_newlines st;
        (* Left-associative and non-associative operators both parse the
           right operand above their own binding power (D-SYN-6). *)
        let lhs =
          match op with
          | `Bin (Ast.Eq | Ast.Not_eq) -> (
              match pointer_type_of_deref lhs with
              | Some ty_expr -> ty_expr
              | None -> lhs)
          | _ -> lhs
        in
        let rhs =
          match op with
          | `Bin Ast.Is_type ->
              let ty = ps.S.p_type st in
              mk (Ast.Expr_type ty) ty.Ast.tspan
          | `Bin (Ast.Eq | Ast.Not_eq)
            when type_shaped_expr lhs && rhs_starts_type st ->
              let ty = ps.S.p_type st in
              mk (Ast.Expr_type ty) ty.Ast.tspan
          | _ -> parse_expr ps st (bp + 1)
        in
        let node =
          match op with
          | `Range inclusive ->
              mk
                (Ast.Expr_range (Some lhs, Some rhs, inclusive))
                (S.span_join lhs.Ast.espan rhs.Ast.espan)
          | `Bin binop ->
              mk
                (Ast.Expr_binary (binop, lhs, rhs))
                (S.span_join lhs.Ast.espan rhs.Ast.espan)
        in
        (* Non-associative operators (comparison, range): a second operator
           at the same level is a syntax error (D-SYN-6), not a chain. *)
        (match (assoc, binary_op st) with
        | false, Some (_, bp2, _) when bp2 = bp ->
            S.error_here st ~code:"E0111"
              "this operator is non-associative; parenthesise to make the \
               grouping explicit"
        | _ -> ());
        parse_binary ps st min_bp node)

and binary_op st =
  let some op bp assoc = Some (op, bp, assoc) in
  match S.peek_kind st with
  | Token.Punct Token.Dot_dot -> some (`Range false) 10 false
  | Token.Punct Token.Dot_dot_eq -> some (`Range true) 10 false
  | Token.Punct Token.Pipe_pipe -> some (`Bin Ast.Or) 20 true
  | Token.Punct Token.Amp_amp -> some (`Bin Ast.And) 30 true
  | Token.Punct Token.Eq_eq -> some (`Bin Ast.Eq) 40 false
  | Token.Punct Token.Not_eq -> some (`Bin Ast.Not_eq) 40 false
  | Token.Punct Token.Lt -> some (`Bin Ast.Lt) 40 false
  | Token.Punct Token.Le -> some (`Bin Ast.Le) 40 false
  | Token.Punct Token.Gt -> some (`Bin Ast.Gt) 40 false
  | Token.Punct Token.Ge -> some (`Bin Ast.Ge) 40 false
  | Token.Keyword Token.Is -> some (`Bin Ast.Is_type) 40 false
  | Token.Punct Token.Pipe -> some (`Bin Ast.Bit_or) 50 true
  | Token.Punct Token.Caret -> some (`Bin Ast.Bit_xor) 60 true
  | Token.Punct Token.Amp -> some (`Bin Ast.Bit_and) 70 true
  | Token.Punct Token.Shl -> some (`Bin Ast.Shl) 80 true
  | Token.Punct Token.Shr -> some (`Bin Ast.Shr) 80 true
  | Token.Punct Token.Plus -> some (`Bin Ast.Add) 90 true
  | Token.Punct Token.Minus -> some (`Bin Ast.Sub) 90 true
  | Token.Punct Token.Plus_percent -> some (`Bin Ast.Add_wrap) 90 true
  | Token.Punct Token.Minus_percent -> some (`Bin Ast.Sub_wrap) 90 true
  | Token.Punct Token.Plus_pipe -> some (`Bin Ast.Add_sat) 90 true
  | Token.Punct Token.Minus_pipe -> some (`Bin Ast.Sub_sat) 90 true
  | Token.Punct Token.Star -> some (`Bin Ast.Mul) 100 true
  | Token.Punct Token.Slash -> some (`Bin Ast.Div) 100 true
  | Token.Punct Token.Percent -> some (`Bin Ast.Rem) 100 true
  | Token.Punct Token.Star_percent -> some (`Bin Ast.Mul_wrap) 100 true
  | Token.Punct Token.Star_pipe -> some (`Bin Ast.Mul_sat) 100 true
  | _ -> None

and parse_unary ps st =
  let tok = S.peek st in
  let unop =
    match tok.Token.kind with
    | Token.Punct Token.Minus -> Some Ast.Neg
    | Token.Punct Token.Bang -> Some Ast.Not
    | Token.Punct Token.Tilde -> Some Ast.Bit_not
    | Token.Punct Token.Amp -> Some Ast.Addr
    | Token.Punct Token.Star -> Some Ast.Deref
    | _ -> None
  in
  match unop with
  | Some op ->
      ignore (S.advance st);
      S.skip_newlines st;
      let operand = parse_expr ps st 110 in
      mk
        (Ast.Expr_unary (op, operand))
        (S.span_join tok.Token.span operand.Ast.espan)
  | None -> parse_postfix ps st (parse_primary ps st)

and parse_postfix ps st expr =
  let tok = S.peek st in
  match tok.Token.kind with
  | Token.Punct Token.Dot -> (
      match S.peek2_kind st with
      | Token.Ident ->
          ignore (S.advance st);
          let field = S.expect_ident st "a field name after `.`" in
          parse_postfix ps st
            (mk
               (Ast.Expr_field (expr, field))
               (S.span_join expr.Ast.espan field.Ast.nspan))
      | Token.Literal Token.Int ->
          ignore (S.advance st);
          let index = S.advance st in
          parse_postfix ps st
            (mk
               (Ast.Expr_tuple_index (expr, index.Token.lexeme))
               (S.span_join expr.Ast.espan index.Token.span))
      | Token.Newline ->
          (* Member-access continuation: [object.\n method()] (D-SYN-2). *)
          ignore (S.advance st);
          S.skip_newlines st;
          let field = S.expect_ident st "a field name after `.`" in
          parse_postfix ps st
            (mk
               (Ast.Expr_field (expr, field))
               (S.span_join expr.Ast.espan field.Ast.nspan))
      | _ -> expr)
  | Token.Punct Token.Dot_question ->
      ignore (S.advance st);
      parse_postfix ps st
        (mk (Ast.Expr_unwrap_optional expr)
           (S.span_join expr.Ast.espan tok.Token.span))
  | Token.Punct Token.Question ->
      ignore (S.advance st);
      parse_postfix ps st
        (mk (Ast.Expr_propagate expr)
           (S.span_join expr.Ast.espan tok.Token.span))
  | Token.Punct Token.LParen ->
      let args, close = parse_args ps st in
      parse_postfix ps st
        (mk (Ast.Expr_call (expr, args)) (S.span_join expr.Ast.espan close))
  | Token.Punct Token.LBracket ->
      ignore (S.advance st);
      S.skip_newlines st;
      let node =
        match S.peek_kind st with
        | Token.Punct (Token.Dot_dot | Token.Dot_dot_eq) ->
            let inclusive = S.at_punct st Token.Dot_dot_eq in
            ignore (S.advance st);
            S.skip_newlines st;
            let hi =
              if S.at_punct st Token.RBracket then None
              else Some (parse_expr ps st 0)
            in
            S.skip_newlines st;
            let close = S.peek st in
            ignore (S.expect_punct st Token.RBracket "`]` after slice");
            mk
              (Ast.Expr_slice (expr, None, hi, inclusive))
              (S.span_join expr.Ast.espan close.Token.span)
        | _ -> (
            (* Parse above range binding power (10) so [items[1..]] can omit
               the slice end; the range operator is handled here. *)
            let inner = parse_expr ps st 11 in
            S.skip_newlines st;
            match S.peek_kind st with
            | Token.Punct (Token.Dot_dot | Token.Dot_dot_eq) ->
                let inclusive = S.at_punct st Token.Dot_dot_eq in
                ignore (S.advance st);
                S.skip_newlines st;
                let hi =
                  if S.at_punct st Token.RBracket then None
                  else Some (parse_expr ps st 0)
                in
                S.skip_newlines st;
                let close = S.peek st in
                ignore (S.expect_punct st Token.RBracket "`]` after slice");
                mk
                  (Ast.Expr_slice (expr, Some inner, hi, inclusive))
                  (S.span_join expr.Ast.espan close.Token.span)
            | _ ->
                let close = S.peek st in
                ignore (S.expect_punct st Token.RBracket "`]` after index");
                mk
                  (Ast.Expr_index (expr, inner))
                  (S.span_join expr.Ast.espan close.Token.span))
      in
      parse_postfix ps st node
  | Token.Punct Token.LBrace
    when (not (S.no_block_call st)) && not (record_like st 0) ->
      (* Block argument sugar: [thread.scope { ... }]. *)
      let block = ps.S.p_block st in
      let arg =
        {
          Ast.arg_name = None;
          arg_spread = false;
          arg_expr = mk (Ast.Expr_block block) block.Ast.bspan;
          arg_span = block.Ast.bspan;
        }
      in
      parse_postfix ps st
        (mk
           (Ast.Expr_call (expr, [ arg ]))
           (S.span_join expr.Ast.espan block.Ast.bspan))
  | _ -> expr

and parse_args ps st =
  ignore (S.advance st);
  let rec go acc =
    S.skip_newlines st;
    if S.at_punct st Token.RParen then
      let close = S.advance st in
      (List.rev acc, close.Token.span)
    else if S.at_eof st then (
      S.error_here st ~code:"E0108" "expected `)` after arguments";
      (List.rev acc, (S.peek st).Token.span))
    else
      let start = (S.peek st).Token.span in
      let arg_spread = S.eat_punct st Token.Ellipsis in
      if arg_spread then S.skip_newlines st;
      let arg_name =
        match (S.peek_kind st, S.peek2_kind st) with
        | Token.Ident, Token.Punct Token.Colon ->
            let name = S.expect_ident st "an argument name" in
            ignore (S.advance st);
            S.skip_newlines st;
            Some name
        | _ -> None
      in
      let arg_expr = parse_expr ps st 0 in
      let arg =
        {
          Ast.arg_name;
          arg_spread;
          arg_expr;
          arg_span = S.span_join start arg_expr.Ast.espan;
        }
      in
      S.skip_newlines st;
      if S.eat_punct st Token.Comma then go (arg :: acc)
      else if S.at_punct st Token.RParen then go (arg :: acc)
      else (
        S.error_here st ~code:"E0108"
          (Printf.sprintf "expected `,` or `)` in arguments, found %s"
             (S.describe (S.peek st)));
        S.synchronise st;
        (List.rev (arg :: acc), (S.peek st).Token.span))
  in
  go []

and parse_primary ps st =
  let tok = S.peek st in
  match tok.Token.kind with
  | Token.Literal kind ->
      ignore (S.advance st);
      mk (Ast.Expr_literal (literal_of tok kind)) tok.Token.span
  | Token.Keyword (Token.True | Token.False) ->
      ignore (S.advance st);
      mk
        (Ast.Expr_literal
           {
             Ast.lkind = Ast.Lit_bool;
             ltext = tok.Token.lexeme;
             lspan = tok.Token.span;
           })
        tok.Token.span
  | Token.Keyword Token.Null ->
      ignore (S.advance st);
      mk Ast.Expr_null tok.Token.span
  | Token.Keyword Token.Error ->
      ignore (S.advance st);
      let head = { Ast.name = "error"; nspan = tok.Token.span } in
      if S.at_punct st Token.Dot then
        match S.peek2_kind st with
        | Token.Ident ->
            (* [error.Context(...)] constructor (D-ERR-6); field access and
               the call are applied by the postfix loop. *)
            mk (Ast.Expr_name [ head ]) tok.Token.span
        | _ -> mk (Ast.Expr_name [ head ]) tok.Token.span
      else mk (Ast.Expr_name [ head ]) tok.Token.span
  | Token.Ident when tok.Token.lexeme = "unreachable" -> (
      match S.peek2_kind st with
      | Token.Punct (Token.LParen | Token.Dot | Token.Eq) ->
          parse_name_or_record ps st
      | _ ->
          ignore (S.advance st);
          mk Ast.Expr_unreachable tok.Token.span)
  | Token.Ident -> parse_name_or_record ps st
  | Token.Intrinsic -> parse_intrinsic ps st
  | Token.Punct Token.Dot -> (
      match S.peek2_kind st with
      | Token.Ident ->
          ignore (S.advance st);
          let name = S.expect_ident st "a variant name after `.`" in
          mk (Ast.Expr_dot_shorthand name)
            (S.span_join tok.Token.span name.Ast.nspan)
      | _ ->
          S.error_here st ~code:"E0109" "expected an expression, found `.`";
          ignore (S.advance st);
          mk Ast.Expr_invalid tok.Token.span)
  | Token.Punct Token.LParen ->
      ignore (S.advance st);
      S.skip_newlines st;
      let inner = parse_expr ps st 0 in
      S.skip_newlines st;
      if S.at_punct st Token.Comma then (
        S.error_here st ~code:"E0117"
          "tuple literals use brackets: `[a, b]`, not `(a, b)`";
        let rec skip () =
          S.skip_newlines st;
          if S.eat_punct st Token.Comma then (
            S.skip_newlines st;
            ignore (parse_expr ps st 0);
            skip ())
        in
        skip ();
        S.skip_newlines st);
      ignore (S.expect_punct st Token.RParen "`)` after expression");
      inner
  | Token.Punct Token.Question ->
      let ty = ps.S.p_type st in
      mk (Ast.Expr_type ty) ty.Ast.tspan
  | Token.Punct Token.LBracket -> parse_list_or_cast ps st
  | Token.Punct Token.LBrace ->
      if record_like st 0 then parse_record ps st None
      else
        let block = ps.S.p_block st in
        mk (Ast.Expr_block block) block.Ast.bspan
  | Token.Keyword Token.Fn ->
      ignore (S.advance st);
      let capture =
        if S.eat_punct st Token.LBracket then (
          S.skip_newlines st;
          let name = S.expect_ident st "an allocator name in `fn[...]`" in
          S.skip_newlines st;
          ignore
            (S.expect_punct st Token.RBracket "`]` after allocator capture");
          Some name)
        else None
      in
      let params = ps.S.p_params st in
      let sig_ = ps.S.p_fn_sig_tail st params in
      let sig_ = { sig_ with Ast.capture } in
      S.skip_newlines st;
      let body = ps.S.p_block st in
      mk
        (Ast.Expr_closure (sig_, body))
        (S.span_join tok.Token.span body.Ast.bspan)
  | Token.Keyword Token.Struct ->
      (* Type expression: `return struct { items: []T, len: usize }` in a
         type-returning function. *)
      ignore (S.advance st);
      S.skip_newlines st;
      let ty = ps.S.p_type st in
      mk (Ast.Expr_type ty) (S.span_join tok.Token.span ty.Ast.tspan)
  | Token.Keyword Token.If -> ps.S.p_if st false
  | Token.Keyword Token.Switch -> ps.S.p_switch st
  | Token.Keyword Token.While -> ps.S.p_while st None
  | Token.Punct Token.Colon -> (
      match (S.peek2_kind st, S.peek_n_kind st 2) with
      | Token.Ident, Token.Keyword Token.While ->
          ignore (S.advance st);
          let label = S.expect_ident st "a label name" in
          ps.S.p_while st (Some label)
      | _ ->
          S.error_here st ~code:"E0109"
            "expected an expression, found `:` (labels are `:name while ...` \
             or `:name for ...`)";
          ignore (S.advance st);
          mk Ast.Expr_invalid tok.Token.span)
  | Token.Keyword Token.Unsafe ->
      ignore (S.advance st);
      S.skip_newlines st;
      let block = ps.S.p_block st in
      mk (Ast.Expr_unsafe block) (S.span_join tok.Token.span block.Ast.bspan)
  | Token.Keyword Token.Comptime -> (
      ignore (S.advance st);
      match S.peek_kind st with
      | Token.Keyword Token.If -> ps.S.p_if st true
      | Token.Punct Token.LBrace ->
          let block = ps.S.p_block st in
          mk (Ast.Expr_comptime block)
            (S.span_join tok.Token.span block.Ast.bspan)
      | _ ->
          S.error_here st ~code:"E0109"
            "expected `{` or `if` after `comptime` in an expression";
          mk Ast.Expr_invalid tok.Token.span)
  | Token.Keyword Token.Asm -> parse_asm ps st
  | _ ->
      S.error_here st ~code:"E0109"
        (Printf.sprintf "expected an expression, found %s" (S.describe tok));
      (match tok.Token.kind with
      | Token.Newline | Token.Eof | Token.Punct Token.RBrace -> ()
      | _ -> ignore (S.advance st));
      mk Ast.Expr_invalid tok.Token.span

and parse_name_or_record ps st =
  let first = S.expect_ident st "a name" in
  if first.Ast.name = "vec" && S.at_punct st Token.LParen then
    (* vec(T, N) { lanes } literal, or vec(T, N) as a type value. *)
    let ty =
      let open_tok = S.advance st in
      let lane = ps.S.p_type st in
      S.skip_newlines st;
      ignore (S.expect_punct st Token.Comma "`,` in vec(T, N)");
      S.skip_newlines st;
      let count = ps.S.p_type st in
      S.skip_newlines st;
      let close = S.peek st in
      ignore (S.expect_punct st Token.RParen "`)` after vec(T, N)");
      let vec_id = first in
      {
        Ast.tdesc = Ast.Ty_applied ([ vec_id ], [ lane; count ]);
        tspan = S.span_join first.Ast.nspan close.Token.span;
      }
      |> fun ty ->
      ignore open_tok;
      ty
    in
    if
      S.at_punct st Token.LBrace
      &&
      match S.peek2_kind st with
      | Token.Keyword
          ( Token.Return | Token.If | Token.Switch | Token.While | Token.For
          | Token.Break | Token.Continue | Token.Defer | Token.Errdefer
          | Token.Var | Token.Const ) ->
          false
      | _ -> true
    then (
      ignore (S.advance st);
      let rec lanes acc =
        S.skip_newlines st;
        if S.at_punct st Token.RBrace then
          let close = S.advance st in
          (List.rev acc, close.Token.span)
        else
          let e = parse_expr ps st 0 in
          S.skip_newlines st;
          ignore (S.eat_punct st Token.Comma);
          lanes (e :: acc)
      in
      let lanes, close = lanes [] in
      mk (Ast.Expr_vec (ty, lanes)) (S.span_join first.Ast.nspan close))
    else mk (Ast.Expr_type ty) ty.Ast.tspan
  else
    (* A dotted path followed by record fields is a struct literal; otherwise
     the path is a name and postfix parsing handles field access. Only
     consume the path here when a record literal follows. *)
    let rec scan_path n =
      match (S.peek_n_kind st n, S.peek_n_kind st (n + 1)) with
      | Token.Punct Token.Dot, Token.Ident -> scan_path (n + 2)
      | Token.Punct Token.LBrace, _ ->
          record_like st n
          || (not (S.no_block_call st))
             && S.peek_n_kind st (n + 1) = Token.Punct Token.RBrace
      | _ -> false
    in
    if scan_path 0 then
      let rec path acc =
        if S.at_punct st Token.Dot then
          match S.peek2_kind st with
          | Token.Ident ->
              ignore (S.advance st);
              path (S.expect_ident st "a name after `.`" :: acc)
          | _ -> List.rev acc
        else List.rev acc
      in
      let path = path [ first ] in
      parse_record ps st (Some path)
    else mk (Ast.Expr_name [ first ]) first.Ast.nspan

and parse_record ps st path =
  let open_tok = S.advance st in
  let rec go acc =
    S.skip_newlines st;
    if S.at_punct st Token.RBrace then
      let close = S.advance st in
      (List.rev acc, close.Token.span)
    else if S.at_eof st then (
      S.error_here st ~code:"E0108" "expected `}` after record literal";
      (List.rev acc, (S.peek st).Token.span))
    else
      let before = S.peek st in
      let name = S.expect_ident st "a field name" in
      (* Progress guarantee: never loop on an unexpected token. *)
      if S.peek st == before then ignore (S.advance st);
      let value =
        if S.eat_punct st Token.Colon then (
          S.skip_newlines st;
          parse_expr ps st 0)
        else mk (Ast.Expr_name [ name ]) name.Ast.nspan
      in
      S.skip_newlines st;
      ignore (S.eat_punct st Token.Comma);
      go ((name, value) :: acc)
  in
  let fields, close = go [] in
  let start =
    match path with
    | Some (head :: _) -> head.Ast.nspan
    | _ -> open_tok.Token.span
  in
  mk (Ast.Expr_record (path, fields)) (S.span_join start close)

and parse_list_or_cast ps st =
  let tok = S.peek st in
  let is_cast =
    match (S.peek2_kind st, S.peek_n_kind st 2) with
    | Token.Punct Token.RBracket, Token.Ident -> true
    | Token.Punct Token.RBracket, Token.Keyword Token.Const -> true
    | Token.Punct Token.RBracket, Token.Punct (Token.Star | Token.Question) ->
        true
    | Token.Punct Token.RBracket, Token.Punct Token.LBracket -> true
    | Token.Punct Token.Star, Token.Punct (Token.RBracket | Token.Colon) -> true
    | (Token.Literal _ | Token.Ident), Token.Punct Token.RBracket -> (
        (* [[16]u8(bytes)] array-type conversion (D-TYP-12), and
           [[2]i32] as a type argument: a list literal cannot be
           followed by a type name, so this is unambiguous. *)
        match S.peek_n_kind st 3 with
        | Token.Ident -> true
        | Token.Keyword Token.Const -> true
        | Token.Punct (Token.Star | Token.Question | Token.LBracket) -> true
        | _ -> false)
    | _ -> false
  in
  if is_cast then (
    let saved = S.no_type_application st in
    S.set_no_type_application st true;
    let ty = ps.S.p_type st in
    S.set_no_type_application st saved;
    mk (Ast.Expr_type ty) ty.Ast.tspan)
  else (
    ignore (S.advance st);
    let rec go acc =
      S.skip_newlines st;
      if S.at_punct st Token.RBracket then
        let close = S.advance st in
        (List.rev acc, close.Token.span)
      else if S.at_eof st then (
        S.error_here st ~code:"E0108" "expected `]` after list literal";
        (List.rev acc, (S.peek st).Token.span))
      else
        let elem = parse_expr ps st 0 in
        S.skip_newlines st;
        if S.eat_punct st Token.Comma then go (elem :: acc)
        else if S.at_punct st Token.RBracket then go (elem :: acc)
        else (
          S.error_here st ~code:"E0108" "expected `,` or `]` in list literal";
          (List.rev (elem :: acc), (S.peek st).Token.span))
    in
    let elems, close = go [] in
    mk (Ast.Expr_list elems) (S.span_join tok.Token.span close))

and parse_intrinsic ps st =
  let tok = S.advance st in
  let name_text =
    let lexeme = tok.Token.lexeme in
    if String.length lexeme > 0 && lexeme.[0] = '@' then
      String.sub lexeme 1 (String.length lexeme - 1)
    else lexeme
  in
  let name = { Ast.name = name_text; nspan = tok.Token.span } in
  if S.at_punct st Token.LParen then (
    ignore (S.advance st);
    let rec go acc =
      S.skip_newlines st;
      if S.at_punct st Token.RParen then
        let close = S.advance st in
        (List.rev acc, close.Token.span)
      else if S.at_eof st then (
        S.error_here st ~code:"E0108" "expected `)` after intrinsic arguments";
        (List.rev acc, (S.peek st).Token.span))
      else
        let arg =
          (* Type-taking intrinsics (D-MET-3): first argument is a type. *)
          let type_first =
            acc = []
            &&
            match name_text with
            | "size_of" | "align_of" | "offset_of" | "type_info"
            | "atomic_lock_free" | "is_zero_valid" | "is_any_bits_valid"
            | "splat" | "vec_load" ->
                true
            | _ -> false
          in
          (* [@type_eq(A, B)] compares two types, and
             [@type_eq(value, T)] reflects on a value: the first
             argument may be a value expression, so a leading name
             parses as an expression and the checker decides whether
             it denotes a type or a value. The second argument is
             always a type. Type-only syntax ([], *, ?, ...) parses
             as a type on either side. *)
          let type_arg =
            type_first || (name_text = "type_eq" && List.length acc < 2)
          in
          let ident_type_arg =
            type_first || (name_text = "type_eq" && List.length acc = 1)
          in
          match S.peek_kind st with
          | Token.Punct
              (Token.LBracket | Token.Star | Token.Question | Token.LBrace)
            when acc = [] || type_arg ->
              (* A leading [ or * starts a type only in first position;
                 later arguments are values, such as the @shuffle lane
                 mask list. [@type_eq] is the exception: both of its
                 arguments are types. *)
              let ty = ps.S.p_type st in
              mk (Ast.Expr_type ty) ty.Ast.tspan
          | Token.Keyword (Token.Fn | Token.Error | Token.Struct)
            when acc = [] || type_arg ->
              let ty = ps.S.p_type st in
              mk (Ast.Expr_type ty) ty.Ast.tspan
          | Token.Ident when ident_type_arg ->
              let ty = ps.S.p_type st in
              mk (Ast.Expr_type ty) ty.Ast.tspan
          | _ -> parse_expr ps st 0
        in
        S.skip_newlines st;
        if S.eat_punct st Token.Comma then go (arg :: acc)
        else if S.at_punct st Token.RParen then go (arg :: acc)
        else (
          S.error_here st ~code:"E0108"
            "expected `,` or `)` in intrinsic arguments";
          (List.rev (arg :: acc), (S.peek st).Token.span))
    in
    let args, close = go [] in
    mk (Ast.Expr_intrinsic (name, args)) (S.span_join tok.Token.span close))
  else mk (Ast.Expr_intrinsic (name, [])) tok.Token.span

and parse_asm ps st =
  let tok = S.advance st in
  ignore (S.expect_punct st Token.LParen "`(` after `asm`");
  S.skip_newlines st;
  let template =
    match S.peek st with
    | { Token.kind = Token.Literal kind; _ } as lit ->
        ignore (S.advance st);
        literal_of lit kind
    | other ->
        S.error_here st ~code:"E0108"
          (Printf.sprintf "expected an assembly template string, found %s"
             (S.describe other));
        { Ast.lkind = Ast.Lit_string; ltext = "\"\""; lspan = other.Token.span }
  in
  let rec operands acc =
    S.skip_newlines st;
    if S.eat_punct st Token.Comma then (
      S.skip_newlines st;
      let operand = parse_expr ps st 0 in
      S.skip_newlines st;
      ignore (S.expect_punct st Token.Colon "`:` before asm operand role");
      S.skip_newlines st;
      let role = S.expect_ident st "an asm operand role" in
      operands ((operand, role) :: acc))
    else List.rev acc
  in
  let operands = operands [] in
  S.skip_newlines st;
  let close = S.peek st in
  ignore (S.expect_punct st Token.RParen "`)` after asm");
  mk
    (Ast.Expr_asm (template, operands))
    (S.span_join tok.Token.span close.Token.span)
