open Va_base
module Token = Va_syntax.Token

let target = Test_harness.default_target
let fixture_source = Complete_syntax_source.source
let fail fmt = Printf.ksprintf failwith fmt

let tokenize_or_fail source =
  match Va_syntax.Lexer.tokenize target source with
  | Ok tokens -> tokens
  | Error diags ->
      fail "complete syntax fixture failed to lex:\n%s"
        (String.concat "\n" (List.map Diagnostic.show diags))

let tokens = tokenize_or_fail fixture_source

let all_keywords =
  [
    Token.Fn;
    Token.Var;
    Token.Const;
    Token.Type;
    Token.Struct;
    Token.Enum;
    Token.Pub;
    Token.Return;
    Token.If;
    Token.Else;
    Token.Switch;
    Token.Case;
    Token.For;
    Token.While;
    Token.Break;
    Token.Continue;
    Token.Defer;
    Token.Errdefer;
    Token.True;
    Token.False;
    Token.Null;
    Token.In;
    Token.Is;
    Token.Comptime;
    Token.Extern;
    Token.Asm;
    Token.Unsafe;
    Token.Error;
  ]

let all_puncts =
  [
    Token.LParen;
    Token.RParen;
    Token.LBracket;
    Token.RBracket;
    Token.LBrace;
    Token.RBrace;
    Token.Comma;
    Token.Colon;
    Token.Dot;
    Token.Dot_question;
    Token.Dot_dot;
    Token.Dot_dot_eq;
    Token.Ellipsis;
    Token.Question;
    Token.Arrow;
    Token.Fat_arrow;
    Token.Plus;
    Token.Minus;
    Token.Star;
    Token.Slash;
    Token.Percent;
    Token.Amp;
    Token.Pipe;
    Token.Caret;
    Token.Tilde;
    Token.Bang;
    Token.Shl;
    Token.Shr;
    Token.Amp_amp;
    Token.Pipe_pipe;
    Token.Eq;
    Token.Eq_eq;
    Token.Not_eq;
    Token.Lt;
    Token.Le;
    Token.Gt;
    Token.Ge;
    Token.Plus_eq;
    Token.Minus_eq;
    Token.Star_eq;
    Token.Slash_eq;
    Token.Percent_eq;
    Token.Amp_eq;
    Token.Pipe_eq;
    Token.Caret_eq;
    Token.Shl_eq;
    Token.Shr_eq;
    Token.Plus_percent;
    Token.Minus_percent;
    Token.Star_percent;
    Token.Plus_pipe;
    Token.Minus_pipe;
    Token.Star_pipe;
  ]

let all_literals =
  [
    Token.Int;
    Token.Float;
    Token.String;
    Token.Raw_string;
    Token.Fenced_string;
    Token.Char;
  ]

let all_doc_styles = [ Token.Line_doc; Token.Block_doc ]
let sorted_unique xs = List.sort_uniq compare xs

let keywords_in tokens =
  List.filter_map
    (fun (tok : Token.t) ->
      match tok.kind with Token.Keyword kw -> Some kw | _ -> None)
    tokens

let puncts_in tokens =
  List.filter_map
    (fun (tok : Token.t) ->
      match tok.kind with Token.Punct punct -> Some punct | _ -> None)
    tokens

let literals_in tokens =
  List.filter_map
    (fun (tok : Token.t) ->
      match tok.kind with Token.Literal lit -> Some lit | _ -> None)
    tokens

let doc_styles_in tokens =
  List.filter_map
    (fun (tok : Token.t) ->
      match tok.kind with Token.Doc_comment style -> Some style | _ -> None)
    tokens

let token_exists tokens kind =
  List.exists (fun (tok : Token.t) -> tok.kind = kind) tokens

let check_token_coverage () =
  let check_set label show expected actual =
    let expected = sorted_unique expected in
    let actual = sorted_unique actual in
    let missing = List.filter (fun x -> not (List.mem x actual)) expected in
    let extra = List.filter (fun x -> not (List.mem x expected)) actual in
    if missing <> [] || extra <> [] then
      fail "%s coverage mismatch: missing=[%s] extra=[%s]" label
        (String.concat ", " (List.map show missing))
        (String.concat ", " (List.map show extra))
  in
  check_set "keyword" Token.keyword_to_string all_keywords (keywords_in tokens);
  check_set "punctuation" Token.punct_to_string all_puncts (puncts_in tokens);
  check_set "literal kind" Token.literal_to_string all_literals
    (literals_in tokens);
  check_set "doc style" Token.doc_style_to_string all_doc_styles
    (doc_styles_in tokens);
  List.iter
    (fun kind ->
      if not (token_exists tokens kind) then
        fail "missing token kind %s" (Token.kind_to_string kind))
    [
      Token.Eof;
      Token.Ident;
      Token.Attribute_open;
      Token.Intrinsic;
      Token.Newline;
    ]

let check_spans () =
  let len = String.length fixture_source in
  let shebang_len = String.length "#!/usr/bin/env va\n" in
  let rec go previous_end = function
    | [] -> fail "token stream must not be empty"
    | (tok : Token.t) :: rest ->
        let start_off = tok.span.start_off in
        let end_off = tok.span.end_off in
        if start_off < previous_end then
          fail "out-of-order span %s" (Span.show tok.span);
        if end_off < start_off || end_off > len then
          fail "span outside source %s" (Span.show tok.span);
        (match tok.kind with
        | Token.Eof ->
            if tok.lexeme <> "" then fail "eof lexeme must be empty";
            if start_off <> len || end_off <> len then
              fail "eof span must be at end of source: %s" (Span.show tok.span)
        | Token.Keyword kw ->
            if tok.lexeme <> Token.keyword_to_string kw then
              fail "keyword lexeme mismatch for %s" (Token.keyword_to_string kw)
        | Token.Punct punct ->
            if tok.lexeme <> Token.punct_to_string punct then
              fail "punctuation lexeme mismatch for %s"
                (Token.punct_to_string punct)
        | Token.Newline ->
            if tok.lexeme <> "\n" then fail "newline lexeme must be \\n"
        | Token.Ident | Token.Literal _ | Token.Attribute_open | Token.Intrinsic
        | Token.Doc_comment _ ->
            let slice =
              String.sub fixture_source start_off (end_off - start_off)
            in
            if slice <> tok.lexeme then
              fail "span slice mismatch at %s: source=%S token=%S"
                (Span.show tok.span) slice tok.lexeme);
        if rest = [] then (
          if tok.kind <> Token.Eof then fail "token stream must end in Eof";
          if start_off < shebang_len then fail "shebang was tokenized")
        else go end_off rest
  in
  go 0 tokens

let check_multiline_tokens () =
  let has ~kind ~predicate =
    List.exists
      (fun (tok : Token.t) -> tok.kind = kind && predicate tok.lexeme)
      tokens
  in
  if
    not
      (has ~kind:(Token.Literal Token.Fenced_string) ~predicate:(fun s ->
           String.contains s '\n' && String.contains s '`'))
  then fail "fenced string token must keep its newlines and backticks";
  if
    not
      (has ~kind:(Token.Literal Token.Raw_string) ~predicate:(fun s ->
           String.length s >= 3 && s.[0] = 'r' && s.[1] = '"'))
  then fail "raw string token missing";
  if
    not
      (has ~kind:(Token.Doc_comment Token.Line_doc) ~predicate:(fun s ->
           String.length s >= 3 && String.sub s 0 3 = "///"))
  then fail "line doc comment missing";
  if
    not
      (has ~kind:(Token.Doc_comment Token.Block_doc) ~predicate:(fun s ->
           String.length s >= 6
           && String.sub s 0 3 = "/**"
           && String.contains s '\n'))
  then fail "multiline block doc comment missing"

let to_crlf source =
  let buf = Buffer.create (String.length source + 32) in
  String.iter
    (fun c ->
      if c = '\n' then Buffer.add_string buf "\r\n" else Buffer.add_char buf c)
    source;
  Buffer.contents buf

let check_crlf_equivalence () =
  let crlf_source = to_crlf fixture_source in
  let crlf_tokens = tokenize_or_fail crlf_source in
  if List.length crlf_tokens <> List.length tokens then
    fail "CRLF fixture produced %d tokens, LF produced %d"
      (List.length crlf_tokens) (List.length tokens);
  List.iter2
    (fun (lf : Token.t) (crlf : Token.t) ->
      if lf.kind <> crlf.kind || lf.lexeme <> crlf.lexeme then
        fail "CRLF token mismatch at %s: LF=%s CRLF=%s" (Span.show lf.span)
          (Token.show lf) (Token.show crlf))
    tokens crlf_tokens;
  let crlf_newline_seen =
    List.exists
      (fun (tok : Token.t) ->
        tok.kind = Token.Newline
        && tok.span.end_off - tok.span.start_off = 2
        && tok.lexeme = "\n")
      crlf_tokens
  in
  if not crlf_newline_seen then fail "CRLF newline token span was not 2 bytes"

let%expect_test "complete syntax fixture" =
  check_token_coverage ();
  check_spans ();
  check_multiline_tokens ();
  check_crlf_equivalence ();
  print_endline "complete syntax fixture: lexes cleanly";
  [%expect {| complete syntax fixture: lexes cleanly |}]
