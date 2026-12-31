open Va_base
module S = Parser_state

let mk desc span = { Ast.tdesc = desc; tspan = span }

let literal_kind = function
  | Token.Int -> Ast.Lit_int
  | Token.Float -> Ast.Lit_float
  | Token.String -> Ast.Lit_string
  | Token.Raw_string -> Ast.Lit_raw_string
  | Token.Fenced_string -> Ast.Lit_fenced_string
  | Token.Char -> Ast.Lit_char

let reject_generics st what =
  if S.at_punct st Token.Lt then (
    let start = (S.peek st).Token.span in
    let depth = ref 0 in
    let rec skip () =
      match S.peek_kind st with
      | Token.Eof | Token.Newline -> ()
      | Token.Punct Token.Lt ->
          incr depth;
          ignore (S.advance st);
          skip ()
      | Token.Punct Token.Gt ->
          decr depth;
          ignore (S.advance st);
          if !depth > 0 then skip ()
      | Token.Punct Token.Shr ->
          depth := !depth - 2;
          ignore (S.advance st);
          if !depth > 0 then skip ()
      | _ ->
          ignore (S.advance st);
          skip ()
    in
    skip ();
    S.error st ~code:"E0110" start
      (Printf.sprintf
         "generic types like `Box<T>` are not supported: %s cannot take type \
          parameters"
         what))

let rec parse_type ps st =
  let first = parse_member ps st in
  if S.at_punct st Token.Pipe then
    let rec go acc =
      if S.eat_punct st Token.Pipe then (
        S.skip_newlines st;
        go (parse_member ps st :: acc))
      else List.rev acc
    in
    let members = go [ first ] in
    let span =
      List.fold_left
        (fun acc t -> S.span_join acc t.Ast.tspan)
        first.Ast.tspan members
    in
    mk (Ast.Ty_union members) span
  else first

and parse_member ps st =
  let tok = S.peek st in
  match tok.Token.kind with
  | Token.Punct Token.Question ->
      ignore (S.advance st);
      let inner = parse_member ps st in
      mk (Ast.Ty_optional inner) (S.span_join tok.Token.span inner.Ast.tspan)
  | Token.Punct Token.Star ->
      ignore (S.advance st);
      let inner = parse_member ps st in
      mk (Ast.Ty_pointer inner) (S.span_join tok.Token.span inner.Ast.tspan)
  | Token.Punct Token.LBracket -> parse_bracket_type ps st
  | _ -> parse_atom ps st

and parse_bracket_type ps st =
  let open_tok = S.advance st in
  let start = open_tok.Token.span in
  S.skip_newlines st;
  match S.peek_kind st with
  | Token.Punct Token.RBracket ->
      ignore (S.advance st);
      let is_const =
        if S.at_keyword st Token.Const then (
          ignore (S.advance st);
          true)
        else false
      in
      let inner = parse_member ps st in
      mk (Ast.Ty_slice (is_const, inner)) (S.span_join start inner.Ast.tspan)
  | Token.Punct Token.Star ->
      ignore (S.advance st);
      S.skip_newlines st;
      if S.eat_punct st Token.Colon then (
        S.skip_newlines st;
        let sentinel = ps.S.p_expr st 0 in
        S.skip_newlines st;
        ignore (S.expect_punct st Token.RBracket "`]` after sentinel");
        let inner = parse_member ps st in
        mk
          (Ast.Ty_sentinel_pointer (Some sentinel, inner))
          (S.span_join start inner.Ast.tspan))
      else (
        ignore (S.expect_punct st Token.RBracket "`]` after `[*`");
        let inner = parse_member ps st in
        mk (Ast.Ty_many_pointer inner) (S.span_join start inner.Ast.tspan))
  | _ ->
      if bracket_has_top_comma st then (
        let elems = parse_type_list ps st in
        S.skip_newlines st;
        let close = S.peek st in
        ignore (S.expect_punct st Token.RBracket "`]` after tuple type");
        mk (Ast.Ty_tuple elems) (S.span_join start close.Token.span))
      else if followed_by_type_after_bracket st then (
        let len = ps.S.p_expr st 0 in
        S.skip_newlines st;
        ignore (S.expect_punct st Token.RBracket "`]` after array length");
        let inner = parse_member ps st in
        mk (Ast.Ty_array (len, inner)) (S.span_join start inner.Ast.tspan))
      else
        let elem = parse_type ps st in
        S.skip_newlines st;
        let close = S.peek st in
        ignore (S.expect_punct st Token.RBracket "`]` after tuple type");
        mk (Ast.Ty_tuple [ elem ]) (S.span_join start close.Token.span)

(* Lookahead only: does the bracket group starting at the current token
   contain a comma at nesting depth zero? *)
and bracket_has_top_comma st =
  let rec go n depth =
    match S.peek_n_kind st n with
    | Token.Eof -> false
    | Token.Punct (Token.LBracket | Token.LParen | Token.LBrace) ->
        go (n + 1) (depth + 1)
    | Token.Punct Token.RBracket ->
        if depth = 0 then false else go (n + 1) (depth - 1)
    | Token.Punct (Token.RParen | Token.RBrace) ->
        if depth = 0 then false else go (n + 1) (depth - 1)
    | Token.Punct Token.Comma -> depth = 0 || go (n + 1) depth
    | _ -> go (n + 1) depth
  in
  go 0 0

(* After the matching []] of the current bracket group, does a type start?
   Distinguishes [[N]T] arrays from [[T]] one-element tuples. A bracket group
   whose content itself starts a composite type ([[4]f64], [?T]) is a tuple. *)
and followed_by_type_after_bracket st =
  match S.peek_kind st with
  | Token.Punct (Token.Question | Token.Star | Token.LBracket | Token.LBrace)
  | Token.Keyword (Token.Fn | Token.Error) ->
      false
  | _ -> (
      let rec find_close n depth =
        match S.peek_n_kind st n with
        | Token.Eof -> None
        | Token.Punct (Token.LBracket | Token.LParen | Token.LBrace) ->
            find_close (n + 1) (depth + 1)
        | Token.Punct Token.RBracket ->
            if depth = 0 then Some n else find_close (n + 1) (depth - 1)
        | Token.Punct (Token.RParen | Token.RBrace) ->
            if depth = 0 then None else find_close (n + 1) (depth - 1)
        | _ -> find_close (n + 1) depth
      in
      match find_close 0 0 with
      | None -> false
      | Some n -> (
          match S.peek_n_kind st (n + 1) with
          | Token.Ident
          | Token.Punct
              (Token.Question | Token.Star | Token.LBracket | Token.LBrace)
          | Token.Keyword (Token.Fn | Token.Error) ->
              true
          | _ -> false))

and parse_type_list ps st =
  S.skip_newlines st;
  if S.at_punct st Token.RBracket || S.at_punct st Token.RParen then []
  else
    let first = parse_type ps st in
    S.skip_newlines st;
    if S.eat_punct st Token.Comma then (
      S.skip_newlines st;
      if S.at_punct st Token.RBracket || S.at_punct st Token.RParen then
        [ first ]
      else first :: parse_type_list ps st)
    else [ first ]

and parse_path st =
  let first = S.expect_ident st "a type name" in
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

and parse_atom ps st =
  let tok = S.peek st in
  match tok.Token.kind with
  | Token.Ident ->
      let path = parse_path st in
      let span =
        List.fold_left
          (fun acc id -> S.span_join acc id.Ast.nspan)
          tok.Token.span path
      in
      if S.at_punct st Token.Lt then (
        reject_generics st "a type";
        mk (Ast.Ty_name path) span)
      else if S.at_punct st Token.LParen && not (S.no_type_application st) then (
        ignore (S.advance st);
        let args = parse_type_list ps st in
        S.skip_newlines st;
        let close = S.peek st in
        ignore (S.expect_punct st Token.RParen "`)` after type arguments");
        mk (Ast.Ty_applied (path, args)) (S.span_join span close.Token.span))
      else mk (Ast.Ty_name path) span
  | Token.Keyword Token.Error ->
      ignore (S.advance st);
      if S.at_punct st Token.Dot then
        match S.peek2_kind st with
        | Token.Ident ->
            ignore (S.advance st);
            let rest = parse_path st in
            let head = { Ast.name = "error"; nspan = tok.Token.span } in
            let path = head :: rest in
            let span =
              List.fold_left
                (fun acc id -> S.span_join acc id.Ast.nspan)
                tok.Token.span path
            in
            mk (Ast.Ty_name path) span
        | _ -> mk Ast.Ty_error tok.Token.span
      else mk Ast.Ty_error tok.Token.span
  | Token.Keyword Token.Null ->
      ignore (S.advance st);
      mk Ast.Ty_null tok.Token.span
  | Token.Keyword (Token.True | Token.False) ->
      ignore (S.advance st);
      mk
        (Ast.Ty_literal
           {
             Ast.lkind = Ast.Lit_bool;
             ltext = tok.Token.lexeme;
             lspan = tok.Token.span;
           })
        tok.Token.span
  | Token.Literal kind ->
      ignore (S.advance st);
      mk
        (Ast.Ty_literal
           {
             Ast.lkind = literal_kind kind;
             ltext = tok.Token.lexeme;
             lspan = tok.Token.span;
           })
        tok.Token.span
  | Token.Punct Token.Minus -> (
      match S.peek2_kind st with
      | Token.Literal Token.Int ->
          ignore (S.advance st);
          let lit = S.advance st in
          let span = S.span_join tok.Token.span lit.Token.span in
          mk
            (Ast.Ty_literal
               {
                 Ast.lkind = Ast.Lit_int;
                 ltext = "-" ^ lit.Token.lexeme;
                 lspan = span;
               })
            span
      | _ ->
          S.error_here st ~code:"E0109"
            "expected a type, found `-` (only negative integer literal types \
             may start with `-`)";
          ignore (S.advance st);
          mk Ast.Ty_invalid tok.Token.span)
  | Token.Punct Token.LBrace ->
      ignore (S.advance st);
      let fields = parse_fields ps st in
      let close = S.peek st in
      ignore (S.expect_punct st Token.RBrace "`}` after record type");
      mk (Ast.Ty_record fields) (S.span_join tok.Token.span close.Token.span)
  | Token.Punct Token.LParen -> (
      ignore (S.advance st);
      S.skip_newlines st;
      if S.eat_punct st Token.RParen then (
        S.error st ~code:"E0109" tok.Token.span
          "empty parentheses are not a type; use `void`";
        mk Ast.Ty_invalid tok.Token.span)
      else
        let elems = parse_type_list ps st in
        S.skip_newlines st;
        let close = S.peek st in
        ignore (S.expect_punct st Token.RParen "`)` after type");
        match elems with
        | [ single ] -> single
        | _ ->
            mk (Ast.Ty_tuple elems)
              (S.span_join tok.Token.span close.Token.span))
  | Token.Keyword Token.Fn ->
      ignore (S.advance st);
      let capture = parse_capture st in
      let params = parse_params ps st in
      let sig_ = parse_fn_sig_tail ps st params in
      let sig_ = { sig_ with Ast.capture } in
      mk (Ast.Ty_fn sig_) tok.Token.span
  | Token.Keyword Token.Extern ->
      (* [extern "c" fn(...): T] callback types (docs/11). *)
      ignore (S.advance st);
      let linkage =
        match S.peek_kind st with
        | Token.Literal Token.String ->
            let tok = S.advance st in
            Some tok.Token.lexeme
        | _ -> Some "\"c\""
      in
      if S.eat_keyword st Token.Fn then
        let params = parse_params ps st in
        let sig_ = parse_fn_sig_tail ps st params in
        mk (Ast.Ty_fn { sig_ with Ast.extern_linkage = linkage }) tok.Token.span
      else (
        S.error_here st ~code:"E0108"
          "expected `fn` after `extern` in a function type";
        mk Ast.Ty_invalid tok.Token.span)
  | Token.Keyword Token.Type ->
      (* `type` is always compile-time known, so a type parameter needs
         no `comptime` keyword: `fn List(T: type): type`. *)
      ignore (S.advance st);
      mk
        (Ast.Ty_name [ { Ast.name = "type"; nspan = tok.Token.span } ])
        tok.Token.span
  | _ ->
      S.error_here st ~code:"E0109"
        (Printf.sprintf "expected a type, found %s" (S.describe tok));
      (match tok.Token.kind with
      | Token.Newline | Token.Eof | Token.Punct Token.RBrace -> ()
      | _ -> ignore (S.advance st));
      mk Ast.Ty_invalid tok.Token.span

and parse_capture st =
  if S.eat_punct st Token.LBracket then (
    S.skip_newlines st;
    let name = S.expect_ident st "an allocator name in `fn[...]`" in
    S.skip_newlines st;
    ignore (S.expect_punct st Token.RBracket "`]` after allocator capture");
    Some name)
  else None

and parse_fields ps st =
  let rec go acc =
    S.skip_newlines st;
    let docs = S.skip_docs st in
    S.skip_newlines st;
    if S.at_punct st Token.RBrace || S.at_eof st then List.rev acc
    else
      let attrs = parse_attributes ps st in
      S.skip_newlines st;
      if S.at_punct st Token.RBrace || S.at_eof st then List.rev acc
      else
        let start = (S.peek st).Token.span in
        (* Granular field visibility (user ruling 2026-12-28): private by
           default, pub per-field opt-in. *)
        let fvis =
          if S.eat_keyword st Token.Pub then
            if S.at_punct st Token.LParen then (
              let lparen = S.advance st in
              let inner = S.advance st in
              ignore (S.expect_punct st Token.RParen "`)` after `pub(`");
              if inner.Token.lexeme = "package" then (
                S.error st ~code:"E0121" lparen.Token.span
                  "`pub(package)` does not exist: a field is `pub` or \
                   unmarked. Unmarked fields are visible inside their package, \
                   so remove `pub(package)`; use `pub` only if other packages \
                   need the field";
                Ast.Private)
              else (
                S.error st ~code:"E0121" inner.Token.span
                  "only `pub` visibility exists, or no marker at all: remove \
                   the parenthesised part";
                Ast.Pub))
            else Ast.Pub
          else Ast.Private
        in
        let fname = S.expect_ident st "a field name" in
        let foptional = S.eat_punct st Token.Question in
        ignore (S.expect_punct st Token.Colon "`:` after field name");
        S.skip_newlines st;
        let fty = parse_type ps st in
        let field =
          {
            Ast.fname;
            fvis;
            foptional;
            fty;
            fattrs = attrs;
            fdocs = docs;
            fspan = S.span_join start fty.Ast.tspan;
          }
        in
        S.skip_newlines st;
        ignore (S.eat_punct st Token.Comma);
        go (field :: acc)
  in
  go []

and parse_attributes ps st =
  let rec go acc =
    match S.peek_kind st with
    | Token.Attribute_open ->
        let open_tok = S.advance st in
        S.skip_newlines st;
        let aname = S.expect_ident st "an attribute name after `#[`" in
        S.skip_newlines st;
        let aargs, anamed =
          if S.eat_punct st Token.LParen then (
            let rec args pos named =
              S.skip_newlines st;
              if S.at_punct st Token.RParen then (List.rev pos, List.rev named)
              else
                (* A named argument [key = value]: an identifier directly
                   followed by [=]. [==] is a different token, so a
                   positional comparison expression is never captured. *)
                let pos, named =
                  match (S.peek_kind st, S.peek2_kind st) with
                  | Token.Ident, Token.Punct Token.Eq ->
                      let key =
                        S.expect_ident st "an attribute argument name"
                      in
                      ignore (S.advance st);
                      S.skip_newlines st;
                      let e = ps.S.p_expr st 0 in
                      (pos, (key, e) :: named)
                  | _ ->
                      let e = ps.S.p_expr st 0 in
                      (e :: pos, named)
                in
                S.skip_newlines st;
                if S.eat_punct st Token.Comma then args pos named
                else (List.rev pos, List.rev named)
            in
            let a = args [] [] in
            ignore (S.expect_punct st Token.RParen "`)` after attribute");
            a)
          else ([], [])
        in
        S.skip_newlines st;
        let close = S.peek st in
        ignore (S.expect_punct st Token.RBracket "`]` after attribute");
        let attr =
          {
            Ast.aname;
            aargs;
            anamed;
            aspan = S.span_join open_tok.Token.span close.Token.span;
          }
        in
        S.skip_newlines st;
        go (attr :: acc)
    | _ -> List.rev acc
  in
  go []

and parse_params ps st =
  ignore (S.expect_punct st Token.LParen "`(` before parameters");
  let rec go acc =
    S.skip_newlines st;
    if S.eat_punct st Token.RParen then List.rev acc
    else if S.at_eof st then (
      S.error_here st ~code:"E0108" "expected `)` after parameters";
      List.rev acc)
    else
      let param = parse_param ps st in
      S.skip_newlines st;
      if S.eat_punct st Token.Comma then go (param :: acc)
      else if S.eat_punct st Token.RParen then List.rev (param :: acc)
      else (
        S.error_here st ~code:"E0108"
          (Printf.sprintf "expected `,` or `)` in parameter list, found %s"
             (S.describe (S.peek st)));
        S.synchronise st;
        List.rev (param :: acc))
  in
  go []

and parse_param ps st =
  let start = (S.peek st).Token.span in
  let pcomptime = S.eat_keyword st Token.Comptime in
  if pcomptime then S.skip_newlines st;
  let prest = S.eat_punct st Token.Ellipsis in
  if prest then S.skip_newlines st;
  match S.peek_kind st with
  | Token.Punct (Token.Comma | Token.RParen) when prest && not pcomptime ->
      {
        Ast.pdesc = Ast.Param_variadic;
        pty = None;
        pcomptime = false;
        prest = false;
        pspan = start;
      }
  | _ ->
      let pdesc =
        match S.peek_kind st with
        | Token.Punct Token.LBracket -> Ast.Param_pattern (ps.S.p_pattern st)
        | Token.Ident -> (
            match S.peek2_kind st with
            | Token.Punct Token.LBrace -> Ast.Param_pattern (ps.S.p_pattern st)
            | _ -> Ast.Param_name (S.expect_ident st "a parameter name"))
        | _ ->
            S.error_here st ~code:"E0109"
              (Printf.sprintf "expected a parameter, found %s"
                 (S.describe (S.peek st)));
            Ast.Param_name (S.expect_ident st "a parameter name")
      in
      S.skip_newlines st;
      let pty =
        if S.eat_punct st Token.Colon then (
          S.skip_newlines st;
          Some (parse_type ps st))
        else (
          S.error_here st ~code:"E0108"
            "parameters require a type annotation: `name: Type`";
          None)
      in
      let end_span = match pty with Some t -> t.Ast.tspan | None -> start in
      let pcomptime =
        match (pcomptime, pdesc, pty) with
        | true, Ast.Param_name id, Some { Ast.tdesc = Ast.Ty_name [ t ]; _ }
          when t.Ast.name = "type" ->
            S.error st ~code:"E0322" start
              ("`comptime " ^ id.Ast.name
             ^ ": type` does not need the `comptime` keyword: a `type` is \
                always known at compile time. Write `" ^ id.Ast.name
             ^ ": type` instead");
            false
        | _ -> pcomptime
      in
      { Ast.pdesc; pty; pcomptime; prest; pspan = S.span_join start end_span }

and parse_fn_sig_tail ps st params =
  let ret =
    if S.eat_punct st Token.Colon then (
      S.skip_newlines st;
      Some (parse_type ps st))
    else None
  in
  { Ast.extern_linkage = None; params; ret; capture = None }
