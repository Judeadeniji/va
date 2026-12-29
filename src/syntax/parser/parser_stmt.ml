open Va_base
module S = Parser_state

let mk desc span docs = { Ast.sdesc = desc; sspan = span; sdocs = docs }

let assign_op st =
  match S.peek_kind st with
  | Token.Punct Token.Eq -> Some Ast.Assign
  | Token.Punct Token.Plus_eq -> Some Ast.Assign_add
  | Token.Punct Token.Minus_eq -> Some Ast.Assign_sub
  | Token.Punct Token.Star_eq -> Some Ast.Assign_mul
  | Token.Punct Token.Slash_eq -> Some Ast.Assign_div
  | Token.Punct Token.Percent_eq -> Some Ast.Assign_rem
  | Token.Punct Token.Amp_eq -> Some Ast.Assign_bit_and
  | Token.Punct Token.Pipe_eq -> Some Ast.Assign_bit_or
  | Token.Punct Token.Caret_eq -> Some Ast.Assign_bit_xor
  | Token.Punct Token.Shl_eq -> Some Ast.Assign_shl
  | Token.Punct Token.Shr_eq -> Some Ast.Assign_shr
  | Token.Punct Token.Plus_pipe_eq -> Some Ast.Assign_add_sat
  | Token.Punct Token.Minus_pipe_eq -> Some Ast.Assign_sub_sat
  | Token.Punct Token.Star_pipe_eq -> Some Ast.Assign_mul_sat
  | _ -> None

let valid_target expr =
  match expr.Ast.edesc with
  | Ast.Expr_name _ | Ast.Expr_field _ | Ast.Expr_index _
  | Ast.Expr_tuple_index _
  | Ast.Expr_unary (Ast.Deref, _) ->
      true
  | Ast.Expr_literal _ | Ast.Expr_null | Ast.Expr_dot_shorthand _
  | Ast.Expr_unary _ | Ast.Expr_binary _ | Ast.Expr_range _ | Ast.Expr_call _
  | Ast.Expr_slice _ | Ast.Expr_propagate _ | Ast.Expr_unwrap_optional _
  | Ast.Expr_list _ | Ast.Expr_vec _ | Ast.Expr_record _ | Ast.Expr_block _
  | Ast.Expr_if _ | Ast.Expr_switch _ | Ast.Expr_while _ | Ast.Expr_closure _
  | Ast.Expr_intrinsic _ | Ast.Expr_type _ | Ast.Expr_unsafe _
  | Ast.Expr_comptime _ | Ast.Expr_asm _ | Ast.Expr_unreachable
  | Ast.Expr_invalid ->
      false

(* Is the current token the start of a declaration item? *)
let at_decl st =
  match S.peek_kind st with
  | Token.Doc_comment _ | Token.Attribute_open -> true
  | Token.Keyword
      ( Token.Fn | Token.Struct | Token.Enum | Token.Type | Token.Const
      | Token.Var | Token.Pub | Token.Extern ) ->
      true
  | Token.Keyword Token.Comptime -> (
      match S.peek2_kind st with
      | Token.Keyword Token.Const -> true
      | _ -> false)
  | Token.Ident -> (
      match (S.peek st).Token.lexeme with
      | "test" | "bench" -> (
          match S.peek2_kind st with
          | Token.Literal (Token.String | Token.Raw_string) -> true
          | _ -> false)
      | _ -> (
          (* Annotated declaration without a keyword (rejected in item parsing): [name: T = expr]. *)
          match S.peek2_kind st with
          | Token.Punct Token.Colon -> true
          | _ -> false))
  | _ -> false

(* [[a, b] = pair] / [Point { x, y } = p] destructuring at statement start:
   a pattern immediately followed by [=]. *)
let at_destructuring st =
  let rec scan n depth =
    match S.peek_n_kind st n with
    | Token.Eof | Token.Newline -> false
    | Token.Punct (Token.LBracket | Token.LBrace | Token.LParen) ->
        scan (n + 1) (depth + 1)
    | Token.Punct (Token.RBracket | Token.RBrace | Token.RParen) ->
        if depth = 1 then
          match S.peek_n_kind st (n + 1) with
          | Token.Punct Token.Eq -> true
          | _ -> false
        else if depth = 0 then false
        else scan (n + 1) (depth - 1)
    | _ -> scan (n + 1) depth
  in
  match S.peek_kind st with
  | Token.Punct Token.LBracket -> scan 0 0
  | Token.Ident -> (
      match S.peek2_kind st with
      | Token.Punct Token.LBrace -> scan 1 0
      | _ -> false)
  | _ -> false

let rec parse_block ps st =
  let open_tok = S.peek st in
  if not (S.eat_punct st Token.LBrace) then (
    S.error_here st ~code:"E0108"
      (Printf.sprintf "expected `{`, found %s" (S.describe open_tok));
    { Ast.bstmts = []; bspan = open_tok.Token.span })
  else
    let rec go acc =
      S.skip_newlines st;
      match S.peek_kind st with
      | Token.Punct Token.RBrace ->
          let close = S.advance st in
          (List.rev acc, close.Token.span)
      | Token.Eof ->
          S.error_here st ~code:"E0108" "expected `}` to close block";
          (List.rev acc, (S.peek st).Token.span)
      | _ ->
          let before = S.position st in
          let stmt = parse_stmt ps st in
          if S.position st = before then ignore (S.advance st);
          (match S.peek_kind st with
          | Token.Newline | Token.Eof | Token.Punct Token.RBrace -> ()
          | _ ->
              if S.prev_kind st <> Token.Punct Token.RBrace then (
                S.error_here st ~code:"E0112"
                  (Printf.sprintf
                     "expected end of line after statement (statements end at \
                      newlines; there are no semicolons), found %s"
                     (S.describe (S.peek st)));
                S.synchronise st));
          go (stmt :: acc)
    in
    let stmts, close = go [] in
    { Ast.bstmts = stmts; bspan = S.span_join open_tok.Token.span close }

and parse_stmt ps st =
  let start = (S.peek st).Token.span in
  if at_decl st then
    let item = ps.S.p_item st in
    mk (Ast.Stmt_decl item) item.Ast.ispan []
  else
    let docs = S.skip_docs st in
    S.skip_newlines st;
    let tok = S.peek st in
    match tok.Token.kind with
    | Token.Keyword Token.Return ->
        ignore (S.advance st);
        let value =
          match S.peek_kind st with
          | Token.Newline | Token.Eof | Token.Punct Token.RBrace -> None
          | _ -> Some (ps.S.p_expr st 0)
        in
        let span =
          match value with
          | Some e -> S.span_join start e.Ast.espan
          | None -> tok.Token.span
        in
        mk (Ast.Stmt_return value) span docs
    | Token.Keyword Token.Break ->
        ignore (S.advance st);
        let label =
          if S.at_punct st Token.Colon then (
            ignore (S.advance st);
            Some (S.expect_ident st "a label name after `break :`"))
          else None
        in
        let value =
          match S.peek_kind st with
          | Token.Newline | Token.Eof | Token.Punct Token.RBrace -> None
          | _ -> Some (ps.S.p_expr st 0)
        in
        let span =
          match value with
          | Some e -> S.span_join start e.Ast.espan
          | None -> tok.Token.span
        in
        mk (Ast.Stmt_break (label, value)) span docs
    | Token.Keyword Token.Continue ->
        ignore (S.advance st);
        let label =
          if S.at_punct st Token.Colon then (
            ignore (S.advance st);
            Some (S.expect_ident st "a label name after `continue :`"))
          else None
        in
        mk (Ast.Stmt_continue label) tok.Token.span docs
    | Token.Keyword Token.Defer ->
        ignore (S.advance st);
        S.skip_newlines st;
        let e = ps.S.p_expr st 0 in
        mk (Ast.Stmt_defer e) (S.span_join start e.Ast.espan) docs
    | Token.Keyword Token.Errdefer ->
        ignore (S.advance st);
        S.skip_newlines st;
        let e = ps.S.p_expr st 0 in
        mk (Ast.Stmt_errdefer e) (S.span_join start e.Ast.espan) docs
    | Token.Keyword Token.For -> parse_for ps st None docs
    | Token.Punct Token.Colon -> (
        match (S.peek2_kind st, S.peek_n_kind st 2) with
        | Token.Ident, Token.Keyword Token.For ->
            ignore (S.advance st);
            let label = S.expect_ident st "a label name" in
            parse_for ps st (Some label) docs
        | _ ->
            let e = ps.S.p_expr st 0 in
            mk (Ast.Stmt_expr e) e.Ast.espan docs)
    | Token.Ident when Option.is_some (S.removed_keyword tok.Token.lexeme) -> (
        match S.peek2_kind st with
        | Token.Punct
            (Token.Eq | Token.Colon | Token.Dot | Token.LParen | Token.LBracket)
          ->
            parse_expr_stmt ps st docs
        | _ ->
            let hint =
              match S.removed_keyword tok.Token.lexeme with
              | Some h -> h
              | None -> ""
            in
            S.error st ~code:"E0115" tok.Token.span hint;
            ignore (S.advance st);
            (* [loop { ... }]: consume the balanced body so its closing
               brace is not mistaken for the enclosing block's. *)
            if S.at_punct st Token.LBrace then
              let rec skip depth =
                match S.peek_kind st with
                | Token.Eof -> ()
                | Token.Punct Token.LBrace ->
                    ignore (S.advance st);
                    skip (depth + 1)
                | Token.Punct Token.RBrace ->
                    ignore (S.advance st);
                    if depth > 1 then skip (depth - 1)
                | _ ->
                    ignore (S.advance st);
                    skip depth
              in
              skip 0
            else S.synchronise st;
            mk Ast.Stmt_invalid tok.Token.span docs)
    | _ ->
        if at_destructuring st then (
          let pat = ps.S.p_pattern st in
          S.skip_newlines st;
          ignore (S.expect_punct st Token.Eq "`=` after destructuring pattern");
          S.skip_newlines st;
          let value = ps.S.p_expr st 0 in
          mk
            (Ast.Stmt_assign (Ast.Target_pattern pat, Ast.Assign, value))
            (S.span_join start value.Ast.espan)
            docs)
        else parse_expr_stmt ps st docs

and parse_expr_stmt ps st docs =
  let expr = ps.S.p_expr st 0 in
  match assign_op st with
  | Some op ->
      if not (valid_target expr) then
        S.error st ~code:"E0119" expr.Ast.espan
          "invalid assignment target: assign to a name, field, index, or \
           dereferenced pointer";
      ignore (S.advance st);
      S.skip_newlines st;
      let value = ps.S.p_expr st 0 in
      mk
        (Ast.Stmt_assign (Ast.Target_expr expr, op, value))
        (S.span_join expr.Ast.espan value.Ast.espan)
        docs
  | None -> mk (Ast.Stmt_expr expr) expr.Ast.espan docs

and parse_for ps st label docs =
  let tok = S.advance st in
  S.skip_newlines st;
  let pat = ps.S.p_pattern st in
  S.skip_newlines st;
  if not (S.eat_keyword st Token.In) then
    S.error_here st ~code:"E0108"
      (Printf.sprintf "expected `in` after for pattern, found %s"
         (S.describe (S.peek st)));
  S.skip_newlines st;
  let saved = S.no_block_call st in
  S.set_no_block_call st true;
  let iterable = ps.S.p_expr st 0 in
  S.set_no_block_call st saved;
  S.skip_newlines st;
  let body =
    if S.at_punct st Token.LBrace then ps.S.p_block st
    else
      let stmt = parse_stmt ps st in
      { Ast.bstmts = [ stmt ]; bspan = stmt.Ast.sspan }
  in
  mk
    (Ast.Stmt_for (label, pat, iterable, body))
    (S.span_join tok.Token.span body.Ast.bspan)
    docs
