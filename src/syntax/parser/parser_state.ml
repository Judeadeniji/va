open Va_base

type t = {
  tokens : Token.t array;
  mutable pos : int;
  mutable diags : Diagnostic.t list;
  mutable no_block_call : bool;
  mutable no_type_application : bool;
}

type parsers = {
  p_expr : t -> int -> Ast.expr;
  p_block : t -> Ast.block;
  p_stmt : t -> Ast.stmt;
  p_type : t -> Ast.ty;
  p_pattern : t -> Ast.pattern;
  p_item : t -> Ast.item;
  p_params : t -> Ast.param list;
  p_fn_sig_tail : t -> Ast.param list -> Ast.fn_sig;
  p_if : t -> bool -> Ast.expr;
  p_while : t -> Ast.ident option -> Ast.expr;
  p_switch : t -> Ast.expr;
}

let make tokens =
  let tokens =
    match tokens with
    | [] -> [| { Token.kind = Token.Eof; lexeme = ""; span = Span.make 0 0 } |]
    | _ -> Array.of_list tokens
  in
  {
    tokens;
    pos = 0;
    diags = [];
    no_block_call = false;
    no_type_application = false;
  }

let diagnostics st = List.rev st.diags
let position st = st.pos

let peek_at st n =
  let i = min (st.pos + n) (Array.length st.tokens - 1) in
  st.tokens.(i)

let peek st = peek_at st 0
let peek_kind st = (peek st).Token.kind
let peek2_kind st = (peek_at st 1).Token.kind
let peek_n_kind st n = (peek_at st n).Token.kind
let at_eof st = match peek_kind st with Token.Eof -> true | _ -> false

let advance st =
  let tok = peek st in
  (match tok.Token.kind with
  | Token.Eof -> ()
  | _ -> st.pos <- min (st.pos + 1) (Array.length st.tokens - 1));
  tok

let error st ~code span message =
  st.diags <- Diagnostic.error ~code ~span message :: st.diags

let error_here st ~code message = error st ~code (peek st).Token.span message

let describe tok =
  match tok.Token.kind with
  | Token.Eof -> "end of file"
  | Token.Ident -> Printf.sprintf "identifier `%s`" tok.Token.lexeme
  | Token.Keyword kw ->
      Printf.sprintf "keyword `%s`" (Token.keyword_to_string kw)
  | Token.Literal lit ->
      Printf.sprintf "%s literal %s"
        (Token.literal_to_string lit)
        tok.Token.lexeme
  | Token.Attribute_open -> "`#[`"
  | Token.Intrinsic -> Printf.sprintf "intrinsic `%s`" tok.Token.lexeme
  | Token.Doc_comment _ -> "documentation comment"
  | Token.Newline -> "end of line"
  | Token.Punct p -> Printf.sprintf "`%s`" (Token.punct_to_string p)

let at_punct st p =
  match peek_kind st with Token.Punct q -> p = q | _ -> false

let at_keyword st kw =
  match peek_kind st with Token.Keyword k -> kw = k | _ -> false

let eat_punct st p =
  if at_punct st p then (
    ignore (advance st);
    true)
  else false

let eat_keyword st kw =
  if at_keyword st kw then (
    ignore (advance st);
    true)
  else false

let expect_punct st p what =
  if eat_punct st p then true
  else (
    error_here st ~code:"E0108"
      (Printf.sprintf "expected %s, found %s" what (describe (peek st)));
    false)

let rec skip_newlines st =
  match peek_kind st with
  | Token.Newline ->
      ignore (advance st);
      skip_newlines st
  | _ -> ()

let skip_newlines_before st p =
  let rec scan n =
    match peek_n_kind st n with
    | Token.Newline -> scan (n + 1)
    | Token.Punct q -> p = q
    | _ -> false
  in
  if scan 0 then (
    skip_newlines st;
    true)
  else false

let skip_docs st =
  let rec go acc =
    match peek st with
    | { Token.kind = Token.Doc_comment style; lexeme; span } ->
        ignore (advance st);
        go ({ Ast.dtext = lexeme; dstyle = style; dspan = span } :: acc)
    | { Token.kind = Token.Newline; _ } ->
        ignore (advance st);
        go acc
    | _ -> List.rev acc
  in
  go []

let span_join a b =
  if a.Span.file_id < 0 then b
  else if b.Span.file_id < 0 then a
  else
    {
      Span.file_id = a.Span.file_id;
      start_off = min a.Span.start_off b.Span.start_off;
      end_off = max a.Span.end_off b.Span.end_off;
    }

let ident_of tok = { Ast.name = tok.Token.lexeme; nspan = tok.Token.span }

let expect_ident st what =
  match peek st with
  | { Token.kind = Token.Ident; _ } as tok ->
      ignore (advance st);
      ident_of tok
  | tok ->
      error_here st ~code:"E0108"
        (Printf.sprintf "expected %s, found %s" what (describe tok));
      { Ast.name = "<missing>"; nspan = tok.Token.span }

let synchronise st =
  let rec go () =
    match peek_kind st with
    | Token.Eof | Token.Newline | Token.Punct Token.RBrace -> ()
    | _ ->
        ignore (advance st);
        go ()
  in
  go ()

let removed_keyword = function
  | "let" ->
      Some
        "`let` is not VA syntax. Write `const x = 42` for a value that never \
         changes, or `var x = 42` if it changes"
  | "val" ->
      Some
        "`val` is not VA syntax. Write `const x = 42` for a value that never \
         changes"
  | "union" ->
      Some
        "`union` is not VA syntax. Write union types with `|`, for example \
         `i32 | str`"
  | "import" ->
      Some "`import` is not VA syntax. Write `const name = @import(\"path\")`"
  | "loop" -> Some "`loop` is not VA syntax. Write `while true { ... }`"
  | "as" ->
      Some
        "`as` is not VA syntax. Convert with the target type, for example \
         `i64(x)`"
  | "distinct" ->
      Some
        "`distinct` is not VA syntax. Named types are already distinct from \
         each other"
  | "undefined" ->
      Some
        "`undefined` is not VA syntax. Values start at their zero value, or \
         use `null` for an optional"
  | "try" | "catch" ->
      Some
        "VA has no exceptions; propagate errors with postfix `?` and inspect \
         them with `@is_error(x)`"
  | "match" -> Some "VA has no `match`; use `switch`"
  | "orelse" ->
      Some
        "`orelse` is not VA syntax. Use `||` for an optional fallback, for \
         example `x || 0`"
  | _ -> None

let no_block_call st = st.no_block_call
let set_no_block_call st v = st.no_block_call <- v
let no_type_application st = st.no_type_application
let set_no_type_application st v = st.no_type_application <- v

let prev_kind st =
  if st.pos = 0 then Token.Eof else st.tokens.(st.pos - 1).Token.kind
