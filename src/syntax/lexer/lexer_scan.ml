open Va_base

let is_digit c = c >= '0' && c <= '9'

let is_ident_start c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c = '_'

let is_ident_char c = is_ident_start c || is_digit c

let has_at source i needle =
  let n = String.length needle in
  if i + n > String.length source then false
  else
    let rec go j = j = n || (source.[i + j] = needle.[j] && go (j + 1)) in
    go 0

let scalar_at source i =
  if Char.code source.[i] < 0x80 then (Char.code source.[i], 1)
  else Lexer_utf8.scalar_at source i

let advance_scalar source i =
  let _, width = scalar_at source i in
  i + width

let punct_at source i =
  if has_at source i "<<=" then Some (Token.Shl_eq, 3)
  else if has_at source i ">>=" then Some (Token.Shr_eq, 3)
  else if has_at source i "..=" then Some (Token.Dot_dot_eq, 3)
  else if has_at source i "..." then Some (Token.Ellipsis, 3)
  else if has_at source i ".." then Some (Token.Dot_dot, 2)
  else if has_at source i ".?" then Some (Token.Dot_question, 2)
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
  else if has_at source i "+|=" then Some (Token.Plus_pipe_eq, 3)
  else if has_at source i "-|=" then Some (Token.Minus_pipe_eq, 3)
  else if has_at source i "*|=" then Some (Token.Star_pipe_eq, 3)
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

let token kind source start end_off =
  {
    Token.kind;
    lexeme = String.sub source start (end_off - start);
    span = Span.make start end_off;
  }

let newline_token start end_off =
  { Token.kind = Token.Newline; lexeme = "\n"; span = Span.make start end_off }

let error ~code source start end_off msg =
  Diagnostic.error ~code
    ~span:(Span.make start (min (String.length source) end_off))
    msg

let skip_line source i =
  let len = String.length source in
  let rec go i =
    if i >= len then i
    else if source.[i] = '\n' || source.[i] = '\r' then i
    else go (i + 1)
  in
  go i

let scan_block_comment ~label source start i =
  let len = String.length source in
  let rec go i depth newlines diags =
    if i >= len then
      let diag =
        error ~code:"E0102" source start (start + 2) ("unterminated " ^ label)
      in
      (len, List.rev newlines, List.rev (diag :: diags), false)
    else if has_at source i "/*" then go (i + 2) (depth + 1) newlines diags
    else if has_at source i "*/" then
      if depth = 1 then (i + 2, List.rev newlines, List.rev diags, true)
      else go (i + 2) (depth - 1) newlines diags
    else
      match source.[i] with
      | '\n' -> go (i + 1) depth (newline_token i (i + 1) :: newlines) diags
      | '\r' ->
          if i + 1 < len && source.[i + 1] = '\n' then
            go (i + 2) depth (newline_token i (i + 2) :: newlines) diags
          else
            let diag =
              error ~code:"E0101" source i (i + 1)
                "carriage return must be followed by line feed"
            in
            go (i + 1) depth newlines (diag :: diags)
      | _ -> go (advance_scalar source i) depth newlines diags
  in
  go i 1 [] []

let skip_shebang source =
  let len = String.length source in
  if len >= 2 && source.[0] = '#' && source.[1] = '!' then
    let rec go i =
      if i >= len then (len, None)
      else
        match source.[i] with
        | '\n' -> (i + 1, None)
        | '\r' when i + 1 < len && source.[i + 1] = '\n' -> (i + 2, None)
        | '\r' ->
            ( i + 1,
              Some
                (error ~code:"E0101" source i (i + 1)
                   "carriage return must be followed by line feed") )
        | _ -> go (i + 1)
    in
    go 2
  else (0, None)

let recover_number_end source start =
  let len = String.length source in
  let rec go i =
    if i >= len then i
    else
      let c = source.[i] in
      if is_ident_char c || c = '.' then go (i + 1)
      else if
        (c = '+' || c = '-')
        && i > start
        &&
        let prev = source.[i - 1] in
        prev = 'e' || prev = 'E' || prev = 'p' || prev = 'P'
      then go (i + 1)
      else i
  in
  go start

let recover_delimited source i quote ~escapes =
  let len = String.length source in
  let rec go i =
    if i >= len then len
    else
      let c = source.[i] in
      if c = quote then i + 1
      else if c = '\n' || c = '\r' then i
      else if escapes && c = '\\' then
        if i + 1 >= len then len
        else if source.[i + 1] = '\n' || source.[i + 1] = '\r' then i + 1
        else
          let _, width = scalar_at source (i + 1) in
          go (i + 1 + width)
      else go (advance_scalar source i)
  in
  go i

let recover_fenced_end source start =
  let len = String.length source in
  let rec go i =
    if i + 2 >= len then len
    else if source.[i] = '`' && source.[i + 1] = '`' && source.[i + 2] = '`'
    then i + 3
    else go (advance_scalar source i)
  in
  go (min len (start + 3))

let scan source =
  let len = String.length source in
  let start, shebang_diag = skip_shebang source in
  let initial_diags =
    match shebang_diag with None -> [] | Some diag -> [ diag ]
  in
  let rec loop i tokens diags =
    if i >= len then
      let eof =
        { Token.kind = Token.Eof; lexeme = ""; span = Span.make len len }
      in
      (List.rev (eof :: tokens), List.rev diags)
    else
      match source.[i] with
      | ' ' | '\t' -> loop (i + 1) tokens diags
      | '\n' -> loop (i + 1) (newline_token i (i + 1) :: tokens) diags
      | '\r' ->
          if i + 1 < len && source.[i + 1] = '\n' then
            loop (i + 2) (newline_token i (i + 2) :: tokens) diags
          else
            let diag =
              error ~code:"E0101" source i (i + 1)
                "carriage return must be followed by line feed"
            in
            loop (i + 1) tokens (diag :: diags)
      | '/' when has_at source i "///" && not (has_at source i "////") ->
          let end_off = skip_line source (i + 3) in
          let doc =
            {
              Token.kind = Token.Doc_comment Token.Line_doc;
              lexeme = String.sub source i (end_off - i);
              span = Span.make i end_off;
            }
          in
          loop end_off (doc :: tokens) diags
      | '/' when has_at source i "//" ->
          loop (skip_line source (i + 2)) tokens diags
      | '/' when has_at source i "/**" && not (has_at source i "/**/") -> (
          let next, _newlines, new_diags, terminated =
            scan_block_comment ~label:"documentation comment" source i (i + 2)
          in
          let diags = List.rev_append new_diags diags in
          match terminated with
          | true ->
              let raw = String.sub source i (next - i) in
              let doc =
                {
                  Token.kind = Token.Doc_comment Token.Block_doc;
                  lexeme = Lexer_literal.normalize_newlines raw;
                  span = Span.make i next;
                }
              in
              loop next (doc :: tokens) diags
          | false -> loop next tokens diags)
      | '/' when has_at source i "/*" ->
          let next, newlines, new_diags, _terminated =
            scan_block_comment ~label:"block comment" source i (i + 2)
          in
          let tokens =
            List.fold_left (fun acc tok -> tok :: acc) tokens newlines
          in
          let diags = List.rev_append new_diags diags in
          loop next tokens diags
      | '"' -> (
          match Lexer_literal.scan_string source i with
          | Ok end_off ->
              loop end_off
                (token (Token.Literal Token.String) source i end_off :: tokens)
                diags
          | Error diag ->
              let resume = recover_delimited source (i + 1) '"' ~escapes:true in
              loop resume tokens (diag :: diags))
      | '`' ->
          if has_at source i "```" then
            match Lexer_literal.scan_fenced_string source i with
            | Ok end_off ->
                let raw = String.sub source i (end_off - i) in
                let lexeme = Lexer_literal.normalize_newlines raw in
                let tok =
                  {
                    Token.kind = Token.Literal Token.Fenced_string;
                    lexeme;
                    span = Span.make i end_off;
                  }
                in
                loop end_off (tok :: tokens) diags
            | Error diag ->
                let resume = recover_fenced_end source i in
                loop resume tokens (diag :: diags)
          else
            let diag =
              error ~code:"E0101" source i (i + 1)
                "expected three backticks to open a fenced string"
            in
            loop (i + 1) tokens (diag :: diags)
      | '\'' -> (
          match Lexer_literal.scan_char source i with
          | Ok end_off ->
              loop end_off
                (token (Token.Literal Token.Char) source i end_off :: tokens)
                diags
          | Error diag ->
              let resume =
                recover_delimited source (i + 1) '\'' ~escapes:true
              in
              loop resume tokens (diag :: diags))
      | 'r' when has_at source i "r\"" -> (
          match Lexer_literal.scan_raw_string source i with
          | Ok end_off ->
              loop end_off
                (token (Token.Literal Token.Raw_string) source i end_off
                :: tokens)
                diags
          | Error diag ->
              let resume =
                recover_delimited source (i + 2) '"' ~escapes:false
              in
              loop resume tokens (diag :: diags))
      | '#' ->
          if has_at source i "#[" then
            loop (i + 2)
              ({
                 Token.kind = Token.Attribute_open;
                 lexeme = "#[";
                 span = Span.make i (i + 2);
               }
              :: tokens)
              diags
          else
            let diag =
              error ~code:"E0101" source i (i + 1) "expected '[' after '#'"
            in
            loop (i + 1) tokens (diag :: diags)
      | '@' ->
          if i + 1 < len && is_ident_start source.[i + 1] then
            let rec scan_ident j =
              if j < len && is_ident_char source.[j] then scan_ident (j + 1)
              else j
            in
            let end_off = scan_ident (i + 2) in
            loop end_off
              ({
                 Token.kind = Token.Intrinsic;
                 lexeme = String.sub source i (end_off - i);
                 span = Span.make i end_off;
               }
              :: tokens)
              diags
          else
            let diag =
              error ~code:"E0107" source i (i + 1)
                "expected an intrinsic name after '@'"
            in
            loop (i + 1) tokens (diag :: diags)
      | c when is_ident_start c ->
          let rec scan_ident j =
            if j < len && is_ident_char source.[j] then scan_ident (j + 1)
            else j
          in
          let end_off = scan_ident (i + 1) in
          let lexeme = String.sub source i (end_off - i) in
          let kind =
            match Token.keyword_of_string lexeme with
            | Some kw -> Token.Keyword kw
            | None -> Token.Ident
          in
          loop end_off
            ({ Token.kind; lexeme; span = Span.make i end_off } :: tokens)
            diags
      | c when is_digit c -> (
          match Lexer_literal.scan_number source i with
          | Ok (lit, end_off) ->
              loop end_off
                (token (Token.Literal lit) source i end_off :: tokens)
                diags
          | Error diag ->
              let resume = recover_number_end source i in
              loop resume tokens (diag :: diags))
      | ';' ->
          let diag =
            error ~code:"E0101" source i (i + 1)
              "semicolons are not used in VA. End each statement with a \
               newline instead"
          in
          loop (i + 1) tokens (diag :: diags)
      | _ -> (
          match punct_at source i with
          | Some (punct, width) ->
              let end_off = i + width in
              loop end_off
                (token (Token.Punct punct) source i end_off :: tokens)
                diags
          | None ->
              let cp, width = scalar_at source i in
              let desc =
                if cp <= 0x7F then Printf.sprintf "%C" source.[i]
                else Printf.sprintf "U+%04X" cp
              in
              let diag =
                error ~code:"E0101" source i (i + width)
                  ("unexpected character " ^ desc)
              in
              loop (i + width) tokens (diag :: diags))
  in
  loop start [] (List.rev initial_diags)

let tokenize_recover (_target : Target.t) source =
  match Lexer_utf8.validate source with
  | _ :: _ as diagnostics ->
      let eof =
        {
          Token.kind = Token.Eof;
          lexeme = "";
          span = Span.make (String.length source) (String.length source);
        }
      in
      ([ eof ], diagnostics)
  | [] -> scan source

let tokenize target source =
  let tokens, diagnostics = tokenize_recover target source in
  match diagnostics with [] -> Ok tokens | _ -> Error diagnostics
