open Va_base
module S = Parser_state

let mk desc span = { Ast.pat_desc = desc; pat_span = span }

let literal_of tok kind =
  {
    Ast.lkind = Parser_type.literal_kind kind;
    ltext = tok.Token.lexeme;
    lspan = tok.Token.span;
  }

(* Literal/range pattern operands must not consume the arm body brace as a
   block argument: [case 0 { ... }] (D-CTL-2, optional [=>]). *)
let parse_operand ps st =
  let saved = S.no_block_call st in
  S.set_no_block_call st true;
  let e = ps.S.p_expr st 200 in
  S.set_no_block_call st saved;
  e

let primitive_type_names =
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
    "never";
  ]

let rec parse_pattern ps st =
  let tok = S.peek st in
  (* Union member and type-switch type patterns: `case i32 { ... }`,
     `case []u8 => |v|`, `case Point => |p|`, and `case Point { ... }`
     when the brace opens an arm body rather than record fields. *)
  let is_type_pattern =
    match tok.Token.kind with
    | Token.Ident when List.mem tok.Token.lexeme primitive_type_names -> true
    | Token.Ident when tok.Token.lexeme <> "_" -> (
        let upper =
          tok.Token.lexeme <> ""
          && tok.Token.lexeme.[0] >= 'A'
          && tok.Token.lexeme.[0] <= 'Z'
        in
        match S.peek2_kind st with
        | Token.Punct Token.Fat_arrow -> upper
        | Token.Punct Token.LParen -> upper
        | Token.Punct Token.LBrace -> (
            (* [case Point { return 1 }] is a type pattern whose arm
               body starts with a statement; [case Point { x, y }] is
               a record pattern. Record fields start with a field
               name, so a statement starter after the brace decides. *)
            upper
            &&
            match S.peek_n_kind st 2 with
            | Token.Keyword
                ( Token.Return | Token.If | Token.Switch | Token.While
                | Token.For | Token.Break | Token.Continue | Token.Defer
                | Token.Errdefer | Token.Var | Token.Const | Token.Unsafe
                | Token.Comptime | Token.Asm ) ->
                true
            | Token.Literal _ | Token.Intrinsic -> true
            | _ -> false)
        | Token.Punct Token.Dot ->
            (* Dotted applied type: `case thread.JoinHandle(i32) => |h|`.
               A dotted path with only an arrow stays an enum variant
               pattern, `case Shape.Circle => |radius|`. *)
            let rec scan n =
              match (S.peek_n_kind st n, S.peek_n_kind st (n + 1)) with
              | Token.Punct Token.Dot, Token.Ident -> scan (n + 2)
              | Token.Punct Token.LParen, _ -> true
              | _ -> false
            in
            scan 1
        | _ -> false)
    | Token.Punct (Token.Question | Token.Star) -> true
    | Token.Punct Token.LBracket -> (
        (* []T, [*]T, [N]T type pattern, not a tuple pattern. *)
        match S.peek2_kind st with
        | Token.Punct Token.RBracket -> true
        | Token.Punct Token.Star -> true
        | Token.Literal Token.Int ->
            S.peek_n_kind st 2 = Token.Punct Token.RBracket
        | _ -> false)
    | Token.Punct Token.LBrace -> true
    | Token.Keyword Token.Fn -> true
    | _ -> false
  in
  if is_type_pattern then
    let ty = ps.S.p_type st in
    mk (Ast.Pat_type ty) ty.Ast.tspan
  else
    match tok.Token.kind with
    | Token.Ident when tok.Token.lexeme = "_" ->
        ignore (S.advance st);
        mk Ast.Pat_wildcard tok.Token.span
    | Token.Punct Token.LBracket ->
        ignore (S.advance st);
        let rec go acc =
          S.skip_newlines st;
          if S.eat_punct st Token.RBracket then List.rev acc
          else if S.at_eof st then (
            S.error_here st ~code:"E0108" "expected `]` after tuple pattern";
            List.rev acc)
          else
            let p = parse_pattern ps st in
            S.skip_newlines st;
            if S.eat_punct st Token.Comma then go (p :: acc)
            else if S.eat_punct st Token.RBracket then List.rev (p :: acc)
            else (
              S.error_here st ~code:"E0108"
                "expected `,` or `]` in tuple pattern";
              List.rev (p :: acc))
        in
        let pats = go [] in
        let span =
          List.fold_left
            (fun acc p -> S.span_join acc p.Ast.pat_span)
            tok.Token.span pats
        in
        mk (Ast.Pat_tuple pats) span
    | Token.Literal kind -> (
        (* Literal or range pattern: [0], ["red"], [1..=9]. *)
        let lo = parse_operand ps st in
        match S.peek_kind st with
        | Token.Punct (Token.Dot_dot | Token.Dot_dot_eq) ->
            let inclusive = S.at_punct st Token.Dot_dot_eq in
            ignore (S.advance st);
            S.skip_newlines st;
            let hi = parse_operand ps st in
            mk
              (Ast.Pat_range (lo, hi, inclusive))
              (S.span_join lo.Ast.espan hi.Ast.espan)
        | _ -> mk (Ast.Pat_literal (literal_of tok kind)) tok.Token.span)
    | Token.Keyword (Token.True | Token.False) ->
        ignore (S.advance st);
        mk
          (Ast.Pat_literal
             {
               Ast.lkind = Ast.Lit_bool;
               ltext = tok.Token.lexeme;
               lspan = tok.Token.span;
             })
          tok.Token.span
    | Token.Punct Token.Minus -> (
        match S.peek2_kind st with
        | Token.Literal Token.Int -> (
            let lo = parse_operand ps st in
            match S.peek_kind st with
            | Token.Punct (Token.Dot_dot | Token.Dot_dot_eq) ->
                let inclusive = S.at_punct st Token.Dot_dot_eq in
                ignore (S.advance st);
                S.skip_newlines st;
                let hi = parse_operand ps st in
                mk
                  (Ast.Pat_range (lo, hi, inclusive))
                  (S.span_join lo.Ast.espan hi.Ast.espan)
            | _ ->
                let text =
                  match lo.Ast.edesc with
                  | Ast.Expr_unary (_, inner) -> (
                      match inner.Ast.edesc with
                      | Ast.Expr_literal lit -> "-" ^ lit.Ast.ltext
                      | _ -> "-")
                  | _ -> "-"
                in
                mk
                  (Ast.Pat_literal
                     {
                       Ast.lkind = Ast.Lit_int;
                       ltext = text;
                       lspan = lo.Ast.espan;
                     })
                  lo.Ast.espan)
        | _ ->
            S.error_here st ~code:"E0109" "expected a pattern, found `-`";
            ignore (S.advance st);
            mk Ast.Pat_invalid tok.Token.span)
    | Token.Ident -> (
        match S.peek2_kind st with
        | Token.Punct Token.Dot ->
            let path = parse_path st in
            let span =
              List.fold_left
                (fun acc id -> S.span_join acc id.Ast.nspan)
                tok.Token.span path
            in
            mk (Ast.Pat_path path) span
        | Token.Punct Token.LBrace ->
            let path = parse_path st in
            ignore (S.advance st);
            let fields = parse_record_fields ps st in
            let close = S.peek st in
            ignore (S.expect_punct st Token.RBrace "`}` after record pattern");
            mk
              (Ast.Pat_record (path, fields))
              (S.span_join tok.Token.span close.Token.span)
        | Token.Punct (Token.Dot_dot | Token.Dot_dot_eq) ->
            let lo = parse_operand ps st in
            let inclusive = S.at_punct st Token.Dot_dot_eq in
            ignore (S.advance st);
            S.skip_newlines st;
            let hi = parse_operand ps st in
            mk
              (Ast.Pat_range (lo, hi, inclusive))
              (S.span_join lo.Ast.espan hi.Ast.espan)
        | _ ->
            ignore (S.advance st);
            mk (Ast.Pat_name (S.ident_of tok)) tok.Token.span)
    | _ ->
        S.error_here st ~code:"E0109"
          (Printf.sprintf "expected a pattern, found %s" (S.describe tok));
        (match tok.Token.kind with
        | Token.Newline | Token.Eof | Token.Punct Token.RBrace -> ()
        | _ -> ignore (S.advance st));
        mk Ast.Pat_invalid tok.Token.span

and parse_path st =
  let first = S.expect_ident st "a name" in
  let rec go acc =
    if S.at_punct st Token.Dot then
      match S.peek2_kind st with
      | Token.Ident ->
          ignore (S.advance st);
          go (S.expect_ident st "a name after `.`" :: acc)
      | _ -> List.rev acc
    else List.rev acc
  in
  go [ first ]

and parse_record_fields ps st =
  let rec go acc =
    S.skip_newlines st;
    if S.at_punct st Token.RBrace || S.at_eof st then List.rev acc
    else
      let before = S.position st in
      let name = S.expect_ident st "a field name in record pattern" in
      if S.position st = before then ignore (S.advance st);
      let sub =
        if S.eat_punct st Token.Colon then (
          S.skip_newlines st;
          Some (parse_pattern ps st))
        else None
      in
      S.skip_newlines st;
      ignore (S.eat_punct st Token.Comma);
      go ((name, sub) :: acc)
  in
  go []
