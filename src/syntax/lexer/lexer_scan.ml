open Va_base

let is_digit c = c >= '0' && c <= '9'

let is_ident_start c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c = '_'

let is_ident_char c = is_ident_start c || is_digit c

let has_at source i needle =
  let n = String.length needle in
  if i + n > String.length source then false
  else
    let rec go j =
      j = n || (source.[i + j] = needle.[j] && go (j + 1))
    in
    go 0

let punct_at source i =
  if has_at source i "<<=" then Some (Token.Shl_eq, 3)
  else if has_at source i ">>=" then Some (Token.Shr_eq, 3)
  else if has_at source i "..=" then Some (Token.Dot_dot_eq, 3)
  else if has_at source i "..." then Some (Token.Ellipsis, 3)
  else if has_at source i ".." then Some (Token.Dot_dot, 2)
  else if has_at source i "->" then Some (Token.Arrow, 2)
  else if has_at source i "=>" then Some (Token.Fat_arrow, 2)
  else if has_at source i "==" then Some (Token.Eq_eq, 2)
  else if has_at source i "!=" then Some (Token.Not_eq, 2)
  else if has_at source i "<=" then Some (Token.Le, 2)
  else if has_at source i ">=" then Some (Token.Ge, 2)
  else if has_at source i "&&" then Some (Token.Amp_amp, 2)
  else if has_at source i "||" then Some (Token.Pipe_pipe, 2)
  else if has_at source i "+=" then Some (Token.Plus_eq, 2)
  else if has_at source i "-=" then Some (Token.Minus_eq, 2)
  else if has_at source i "*=" then Some (Token.Star_eq, 2)
  else if has_at source i "/=" then Some (Token.Slash_eq, 2)
  else if has_at source i "%=" then Some (Token.Percent_eq, 2)
  else if has_at source i "&=" then Some (Token.Amp_eq, 2)
  else if has_at source i "|=" then Some (Token.Pipe_eq, 2)
  else if has_at source i "^=" then Some (Token.Caret_eq, 2)
  else if has_at source i "+%" then Some (Token.Plus_percent, 2)
  else if has_at source i "-%" then Some (Token.Minus_percent, 2)
  else if has_at source i "*%" then Some (Token.Star_percent, 2)
  else if has_at source i "+|" then Some (Token.Plus_pipe, 2)
  else if has_at source i "-|" then Some (Token.Minus_pipe, 2)
  else if has_at source i "*|" then Some (Token.Star_pipe, 2)
  else if has_at source i "<<" then Some (Token.Shl, 2)
  else if has_at source i ">>" then Some (Token.Shr, 2)
  else
    match source.[i] with
    | '(' -> Some (Token.LParen, 1)
    | ')' -> Some (Token.RParen, 1)
    | '[' -> Some (Token.LBracket, 1)
    | ']' -> Some (Token.RBracket, 1)
    | '{' -> Some (Token.LBrace, 1)
    | '}' -> Some (Token.RBrace, 1)
    | ',' -> Some (Token.Comma, 1)
    | ':' -> Some (Token.Colon, 1)
    | '.' -> Some (Token.Dot, 1)
    | '?' -> Some (Token.Question, 1)
    | '+' -> Some (Token.Plus, 1)
    | '-' -> Some (Token.Minus, 1)
    | '*' -> Some (Token.Star, 1)
    | '/' -> Some (Token.Slash, 1)
    | '%' -> Some (Token.Percent, 1)
    | '&' -> Some (Token.Amp, 1)
    | '|' -> Some (Token.Pipe, 1)
    | '^' -> Some (Token.Caret, 1)
    | '~' -> Some (Token.Tilde, 1)
    | '!' -> Some (Token.Bang, 1)
    | '=' -> Some (Token.Eq, 1)
    | '<' -> Some (Token.Lt, 1)
    | '>' -> Some (Token.Gt, 1)
    | _ -> None

let advance_scalar source i =
  let b = Char.code source.[i] in
  if b < 0x80 then i + 1
  else
    let _, width = Lexer_utf8.scalar_at source i in
    i + width

let token kind source start end_off =
  {
    Token.kind;
    lexeme = String.sub source start (end_off - start);
    span = Span.make start end_off;
  }

let newline_token start end_off =
  { Token.kind = Token.Newline; lexeme = "\n"; span = Span.make start end_off }

let err ~code source start end_off msg =
  let len = String.length source in
  let end_off = min len (max start end_off) in
  Error
    [
      Diagnostic.error ~code
        ~span:(Span.make start end_off)
        msg;
    ]

let skip_line source i =
  let len = String.length source in
  let rec go i =
    if i >= len then i
    else if source.[i] = '\n' || source.[i] = '\r' then i
    else go (i + 1)
  in
  go i

let scan_block_comment source start i =
  let len = String.length source in
  let rec go i depth acc =
    if i >= len then
      err ~code:"E0102" source start (start + 2)
        "unterminated block comment"
    else if i + 1 < len && source.[i] = '/' && source.[i + 1] = '*' then
      go (i + 2) (depth + 1) acc
    else if i + 1 < len && source.[i] = '*' && source.[i + 1] = '/' then
      if depth = 1 then Ok (i + 2, List.rev acc)
      else go (i + 2) (depth - 1) acc
    else
      match source.[i] with
      | '\n' -> go (i + 1) depth (newline_token i (i + 1) :: acc)
      | '\r' ->
          if i + 1 < len && source.[i + 1] = '\n' then
            go (i + 2) depth (newline_token i (i + 2) :: acc)
          else
            err ~code:"E0101" source i (i + 1)
              "carriage return must be followed by line feed"
      | _ -> go (advance_scalar source i) depth acc
  in
  go i 1 []

let tokenize (_target : Target.t) source =
  let len = String.length source in
  let rec loop i acc =
    if i >= len then
      Ok
        (List.rev
           ({
              Token.kind = Token.Eof;
              lexeme = "";
              span = Span.make len len;
            }
           :: acc))
    else
      match source.[i] with
      | ' ' | '\t' -> loop (i + 1) acc
      | '\n' -> loop (i + 1) (newline_token i (i + 1) :: acc)
      | '\r' ->
          if i + 1 < len && source.[i + 1] = '\n' then
            loop (i + 2) (newline_token i (i + 2) :: acc)
          else
            err ~code:"E0101" source i (i + 1)
              "carriage return must be followed by line feed"
      | '/' when has_at source i "//" ->
          loop (skip_line source (i + 2)) acc
      | '/' when has_at source i "/*" -> (
          match scan_block_comment source i (i + 2) with
          | Error _ as error -> error
          | Ok (next, newlines) ->
              let acc =
                List.fold_left (fun acc tok -> tok :: acc) acc newlines
              in
              loop next acc)
      | '"' -> (
          match Lexer_literal.scan_string source i with
          | Error diag -> Error [diag]
          | Ok end_off ->
              loop end_off
                (token (Token.Literal Token.String) source i end_off :: acc))
      | '`' ->
          if has_at source i "```" then
            match Lexer_literal.scan_fenced_string source i with
            | Error diag -> Error [diag]
            | Ok end_off ->
                let raw = String.sub source i (end_off - i) in
                let lexeme = Lexer_literal.normalize_newlines raw in
                loop end_off
                  ({
                     Token.kind = Token.Literal Token.Fenced_string;
                     lexeme;
                     span = Span.make i end_off;
                   }
                  :: acc)
          else
            err ~code:"E0101" source i (i + 1)
              "expected three backticks to open a fenced string"
      | '\'' -> (
          match Lexer_literal.scan_char source i with
          | Error diag -> Error [diag]
          | Ok end_off ->
              loop end_off
                (token (Token.Literal Token.Char) source i end_off :: acc))
      | 'r' when has_at source i "r\"" -> (
          match Lexer_literal.scan_raw_string source i with
          | Error diag -> Error [diag]
          | Ok end_off ->
              loop end_off
                (token (Token.Literal Token.Raw_string) source i end_off :: acc))
      | '#' ->
          if has_at source i "#[" then
            loop (i + 2)
              ({
                 Token.kind = Token.Attribute_open;
                 lexeme = "#[";
                 span = Span.make i (i + 2);
               }
              :: acc)
          else
            err ~code:"E0101" source i (i + 1) "expected '[' after '#'"
      | '@' ->
          if i + 1 < len && is_ident_start source.[i + 1] then
            let rec scan j =
              if j < len && is_ident_char source.[j] then scan (j + 1) else j
            in
            let end_off = scan (i + 2) in
            loop end_off
              ({
                 Token.kind = Token.Intrinsic;
                 lexeme = String.sub source i (end_off - i);
                 span = Span.make i end_off;
               }
              :: acc)
          else
            err ~code:"E0107" source i (i + 1)
              "expected an intrinsic name after '@'"
      | c when is_ident_start c ->
          let rec scan j =
            if j < len && is_ident_char source.[j] then scan (j + 1) else j
          in
          let end_off = scan (i + 1) in
          let lexeme = String.sub source i (end_off - i) in
          let kind =
            match Token.keyword_of_string lexeme with
            | Some kw -> Token.Keyword kw
            | None -> Token.Ident
          in
          loop end_off
            ({ Token.kind; lexeme; span = Span.make i end_off } :: acc)
      | c when is_digit c -> (
          match Lexer_literal.scan_number source i with
          | Error diag -> Error [diag]
          | Ok (lit, end_off) ->
              loop end_off
                (token (Token.Literal lit) source i end_off :: acc))
      | ';' ->
          err ~code:"E0101" source i (i + 1)
            "semicolons are not part of VA syntax"
      | _ -> (
          match punct_at source i with
          | Some (punct, width) ->
              let end_off = i + width in
              loop end_off
                (token (Token.Punct punct) source i end_off :: acc)
          | None ->
              let cp, width =
                if Char.code source.[i] < 0x80 then (Char.code source.[i], 1)
                else Lexer_utf8.scalar_at source i
              in
              let desc =
                if cp <= 0x7F then Printf.sprintf "%C" source.[i]
                else Printf.sprintf "U+%04X" cp
              in
              err ~code:"E0101" source i (i + width)
                ("unexpected character " ^ desc))
  in
  match Lexer_utf8.validate source with
  | Error diag -> Error [diag]
  | Ok () -> loop 0 []
