open Va_base
module S = Parser_state

let mk desc span = { Ast.edesc = desc; espan = span }

let parse_capture st =
  if S.eat_punct st Token.Pipe then (
    S.skip_newlines st;
    let name = S.expect_ident st "a capture name" in
    S.skip_newlines st;
    ignore (S.expect_punct st Token.Pipe "`|` after capture");
    Some name)
  else None

let parse_header_expr ps st =
  let saved = S.no_block_call st in
  S.set_no_block_call st true;
  let e = ps.S.p_expr st 0 in
  S.set_no_block_call st saved;
  e

(* [if (maybe) |value|] / [while (maybe) |value|]: the capture pipe would
   otherwise be read as bitwise-or, so a parenthesised condition followed
   by [|] is parsed as a primary only. *)
let parse_cond_and_capture ps st =
  let capture_follows =
    if S.at_punct st Token.LParen then
      let rec scan n depth =
        match S.peek_n_kind st n with
        | Token.Eof -> false
        | Token.Punct (Token.LParen | Token.LBracket | Token.LBrace) ->
            scan (n + 1) (depth + 1)
        | Token.Punct Token.RParen ->
            if depth = 1 then
              match S.peek_n_kind st (n + 1) with
              | Token.Punct Token.Pipe -> true
              | _ -> false
            else scan (n + 1) (depth - 1)
        | Token.Punct (Token.RBracket | Token.RBrace) ->
            if depth = 0 then false else scan (n + 1) (depth - 1)
        | _ -> scan (n + 1) depth
      in
      scan 0 0
    else false
  in
  if capture_follows then (
    let cond = ps.S.p_expr st 200 in
    S.skip_newlines st;
    (cond, parse_capture st))
  else
    let cond = parse_header_expr ps st in
    S.skip_newlines st;
    (cond, None)

let rec parse_if ps st comptime =
  let tok = S.advance st in
  S.skip_newlines st;
  let cond, capture = parse_cond_and_capture ps st in
  S.skip_newlines st;
  let then_block = ps.S.p_block st in
  let else_branch =
    let saved_pos_newlines =
      (* [else] may follow on the next line; only consume the newlines when
         an [else] actually follows, so statement termination is preserved
         otherwise. Lookahead without consuming: *)
      let rec scan n =
        match S.peek_n_kind st n with
        | Token.Newline -> scan (n + 1)
        | Token.Keyword Token.Else -> true
        | _ -> false
      in
      scan 0
    in
    if saved_pos_newlines then (
      S.skip_newlines st;
      ignore (S.advance st);
      S.skip_newlines st;
      match S.peek_kind st with
      | Token.Keyword Token.If -> Some (Ast.Else_if (parse_if ps st false))
      | _ -> Some (Ast.Else_block (ps.S.p_block st)))
    else None
  in
  let end_span =
    match else_branch with
    | Some (Ast.Else_block b) -> b.Ast.bspan
    | Some (Ast.Else_if e) -> e.Ast.espan
    | None -> then_block.Ast.bspan
  in
  mk
    (Ast.Expr_if
       {
         Ast.if_comptime = comptime;
         if_cond = cond;
         if_capture = capture;
         if_then = then_block;
         if_else = else_branch;
       })
    (S.span_join tok.Token.span end_span)

let parse_while ps st label =
  let tok = S.advance st in
  S.skip_newlines st;
  let cond, capture = parse_cond_and_capture ps st in
  S.skip_newlines st;
  let body =
    if S.at_punct st Token.LBrace then ps.S.p_block st
    else
      (* Braceless single-statement body, as in the D-MET-1 example
         [while (n < 1000) n *= 2]. Braces are the documented norm
         (D-CTL-1); this accepts the attested form. *)
      let stmt = ps.S.p_stmt st in
      { Ast.bstmts = [ stmt ]; bspan = stmt.Ast.sspan }
  in
  mk
    (Ast.Expr_while (label, cond, capture, body))
    (S.span_join tok.Token.span body.Ast.bspan)

let rec parse_switch ps st =
  let tok = S.advance st in
  S.skip_newlines st;
  let scrutinee = parse_header_expr ps st in
  S.skip_newlines st;
  ignore (S.expect_punct st Token.LBrace "`{` after switch value");
  let rec arms acc =
    S.skip_newlines st;
    ignore (S.skip_docs st);
    S.skip_newlines st;
    match S.peek_kind st with
    | Token.Punct Token.RBrace ->
        let close = S.advance st in
        (List.rev acc, close.Token.span)
    | Token.Eof ->
        S.error_here st ~code:"E0108" "expected `}` after switch arms";
        (List.rev acc, (S.peek st).Token.span)
    | Token.Keyword Token.Case ->
        let arm = parse_arm ps st in
        arms (arm :: acc)
    | Token.Keyword Token.Else ->
        let start = (S.advance st).Token.span in
        S.skip_newlines st;
        ignore (S.eat_punct st Token.Fat_arrow);
        S.skip_newlines st;
        let body = ps.S.p_block st in
        let arm =
          {
            Ast.arm_pat = None;
            arm_guard = None;
            arm_payload = [];
            arm_body = body;
            arm_span = S.span_join start body.Ast.bspan;
          }
        in
        arms (arm :: acc)
    | _ ->
        S.error_here st ~code:"E0109"
          (Printf.sprintf "expected `case` or `else` in switch, found %s"
             (S.describe (S.peek st)));
        S.synchronise st;
        S.skip_newlines st;
        arms acc
  in
  let arms, close = arms [] in
  mk (Ast.Expr_switch (scrutinee, arms)) (S.span_join tok.Token.span close)

and parse_arm ps st =
  let start = (S.advance st).Token.span in
  S.skip_newlines st;
  let pat = ps.S.p_pattern st in
  S.skip_newlines st;
  let guard =
    if S.eat_keyword st Token.If then (
      S.skip_newlines st;
      Some (parse_header_expr ps st))
    else None
  in
  S.skip_newlines st;
  let has_arrow = S.eat_punct st Token.Fat_arrow in
  if has_arrow then S.skip_newlines st;
  let payload =
    if S.at_punct st Token.Pipe then (
      if not has_arrow then
        S.error_here st ~code:"E0118"
          "payload bindings require `=>`: `case Shape.Circle => |r| { ... }` \
           (D-CTL-2)";
      ignore (S.advance st);
      let rec names acc =
        S.skip_newlines st;
        if S.eat_punct st Token.Pipe then List.rev acc
        else
          let name = S.expect_ident st "a payload binding name" in
          S.skip_newlines st;
          ignore (S.eat_punct st Token.Comma);
          names (name :: acc)
      in
      let names = names [] in
      S.skip_newlines st;
      names)
    else []
  in
  let body = ps.S.p_block st in
  {
    Ast.arm_pat = Some pat;
    arm_guard = guard;
    arm_payload = payload;
    arm_body = body;
    arm_span = S.span_join start body.Ast.bspan;
  }
