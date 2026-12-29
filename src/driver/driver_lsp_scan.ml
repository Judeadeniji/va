open Va_base
open Driver_lsp_json
module T = Va_syntax.Token

let tokens target text =
  let output = Va_syntax.Lexer.tokenize_recover target text in
  List.filter
    (fun (tok : T.t) ->
      match tok.kind with T.Newline | T.Eof -> false | _ -> true)
    output.tokens

let comments target text =
  let toks = tokens target text in
  let doc_comments =
    List.filter_map
      (fun (tok : T.t) ->
        match tok.kind with
        | T.Doc_comment _ -> Some (tok.span.Span.start_off, tok.span.end_off)
        | _ -> None)
      toks
  in
  (* Ordinary comments are dropped by the lexer. Scan the text while
     skipping string and char literal token spans, so comment markers
     inside literals do not count. *)
  let literals =
    List.filter_map
      (fun (tok : T.t) ->
        match tok.kind with
        | T.Literal _ | T.Doc_comment _ ->
            Some (tok.span.Span.start_off, tok.span.end_off)
        | _ -> None)
      toks
    |> List.sort compare
  in
  let n = String.length text in
  let rec skip_literal i = function
    | (start, stop) :: rest when i >= start && i < stop -> (stop, rest)
    | (_, stop) :: rest as all ->
        if stop <= i then skip_literal i rest else (i, all)
    | [] -> (i, [])
  in
  let rec block_end i depth =
    if i + 1 >= n then n
    else if text.[i] = '/' && text.[i + 1] = '*' then
      block_end (i + 2) (depth + 1)
    else if text.[i] = '*' && text.[i + 1] = '/' then
      if depth = 1 then i + 2 else block_end (i + 2) (depth - 1)
    else block_end (i + 1) depth
  in
  let rec go i lits acc =
    if i >= n then List.rev acc
    else
      let i, lits = skip_literal i lits in
      if i >= n then List.rev acc
      else if i + 1 < n && text.[i] = '/' && text.[i + 1] = '/' then (
        let stop = ref i in
        while !stop < n && text.[!stop] <> '\n' do
          incr stop
        done;
        go !stop lits ((i, !stop) :: acc))
      else if i + 1 < n && text.[i] = '/' && text.[i + 1] = '*' then
        let stop = block_end (i + 2) 1 in
        go stop lits ((i, stop) :: acc)
      else go (i + 1) lits acc
  in
  let ordinary = go 0 literals [] in
  List.sort compare (doc_comments @ ordinary)

let with_prev_next toks =
  let arr = Array.of_list toks in
  Array.to_list
    (Array.mapi
       (fun i tok ->
         let prev = if i > 0 then Some arr.(i - 1) else None in
         let next =
           if i + 1 < Array.length arr then Some arr.(i + 1) else None
         in
         (prev, tok, next))
       arr)

let is_dot = function Some { T.kind = T.Punct T.Dot; _ } -> true | _ -> false

let occurrences target text word =
  tokens target text
  |> List.filter_map (fun (tok : T.t) ->
      match tok.kind with
      | T.Ident when tok.lexeme = word ->
          Some (tok.span.Span.start_off, tok.span.end_off)
      | _ -> None)

let bare_occurrences target text word =
  tokens target text |> with_prev_next
  |> List.filter_map (fun (prev, (tok : T.t), _) ->
      match tok.kind with
      | T.Ident when tok.lexeme = word && not (is_dot prev) ->
          Some (tok.span.Span.start_off, tok.span.end_off)
      | _ -> None)

let qualified_occurrences target text ~alias word =
  let toks = tokens target text in
  let arr = Array.of_list toks in
  let acc = ref [] in
  for i = 2 to Array.length arr - 1 do
    let tok = arr.(i) in
    match tok.kind with
    | T.Ident when tok.lexeme = word ->
        if
          is_dot (Some arr.(i - 1))
          && arr.(i - 2).T.kind = T.Ident
          && arr.(i - 2).lexeme = alias
        then acc := (tok.span.Span.start_off, tok.span.end_off) :: !acc
    | _ -> ()
  done;
  List.rev !acc

let brace_pairs target text =
  let stack = ref [] in
  let pairs = ref [] in
  List.iter
    (fun (tok : T.t) ->
      match tok.kind with
      | T.Punct T.LBrace -> stack := tok.span.Span.start_off :: !stack
      | T.Punct T.RBrace -> (
          match !stack with
          | open_off :: rest ->
              stack := rest;
              pairs := (open_off, tok.span.end_off) :: !pairs
          | [] -> ())
      | _ -> ())
    (tokens target text);
  List.sort compare !pairs

let folding_json text start_off end_off kind =
  let start_line, start_char =
    Driver_lsp_pos.position_of_offset text start_off
  in
  let end_line, end_char = Driver_lsp_pos.position_of_offset text end_off in
  if end_line <= start_line then None
  else
    Some
      (JObj
         ([
            ("startLine", JNum (float_of_int start_line));
            ("startCharacter", JNum (float_of_int start_char));
            ("endLine", JNum (float_of_int end_line));
            ("endCharacter", JNum (float_of_int end_char));
          ]
         @ match kind with Some k -> [ ("kind", JStr k) ] | None -> []))

let folding_ranges target text =
  let braces =
    brace_pairs target text
    |> List.filter_map (fun (open_off, close_end) ->
        (* Fold from the opening brace line to the line before the closing
           brace when the brace sits on its own line, so it stays visible. *)
        let close_line_start, _ =
          Driver_lsp_pos.line_bounds text (close_end - 1)
        in
        let before_close =
          String.sub text close_line_start (close_end - 1 - close_line_start)
          |> String.trim
        in
        let end_off =
          if before_close = "" then max open_off (close_line_start - 1)
          else close_end - 1
        in
        folding_json text open_off end_off None)
  in
  let block_comments =
    comments target text
    |> List.filter_map (fun (start, stop) ->
        folding_json text start (stop - 1) (Some "comment"))
  in
  let imports =
    (* Consecutive import binding lines fold as one group. *)
    let lines = String.split_on_char '\n' text in
    let is_import line =
      let line = String.trim line in
      (String.starts_with ~prefix:"const " line
      || String.starts_with ~prefix:"pub const " line)
      && String.length line > 8
      &&
      let rec find i =
        i + 8 <= String.length line
        && (String.sub line i 8 = "@import(" || find (i + 1))
      in
      find 0
    in
    let rec groups idx run acc = function
      | [] -> if run >= 2 then (idx - run, idx - 1) :: acc else acc
      | line :: rest ->
          if is_import line then groups (idx + 1) (run + 1) acc rest
          else
            groups (idx + 1) 0
              (if run >= 2 then (idx - run, idx - 1) :: acc else acc)
              rest
    in
    groups 0 0 [] lines
    |> List.map (fun (first, last) ->
        JObj
          [
            ("startLine", JNum (float_of_int first));
            ("startCharacter", JNum 0.0);
            ("endLine", JNum (float_of_int last));
            ("endCharacter", JNum 0.0);
            ("kind", JStr "imports");
          ])
  in
  braces @ block_comments @ imports

let selection_range target text offset =
  let n = String.length text in
  let word_range =
    match Driver_lsp_pos.word_at text offset with
    | Some (_, start, stop) -> (start, stop)
    | None -> (min offset n, min offset n)
  in
  let line_start, line_stop = Driver_lsp_pos.line_bounds text offset in
  let trim_start = ref line_start in
  while !trim_start < line_stop && text.[!trim_start] = ' ' do
    incr trim_start
  done;
  let enclosing =
    brace_pairs target text
    |> List.filter (fun (open_off, close_end) ->
        open_off <= offset && offset < close_end)
    |> List.sort (fun (a, b) (c, d) -> compare (b - a) (d - c))
  in
  let ranges =
    [ word_range; (!trim_start, line_stop) ] @ enclosing @ [ (0, n) ]
    |> List.fold_left
         (fun acc range ->
           match acc with
           | prev :: _ when prev = range -> acc
           | _ -> range :: acc)
         []
    |> List.rev
  in
  (* Keep only ranges that strictly contain the previous one. *)
  let rec keep prev = function
    | [] -> []
    | (start, stop) :: rest ->
        let pstart, pstop = prev in
        if start <= pstart && stop >= pstop && (start, stop) <> prev then
          (start, stop) :: keep (start, stop) rest
        else keep prev rest
  in
  let ranges =
    match ranges with
    | first :: rest -> first :: keep first rest
    | [] -> [ (0, n) ]
  in
  let rec build = function
    | [] -> JNull
    | [ (start, stop) ] ->
        JObj [ ("range", Driver_lsp_pos.range_json text start stop) ]
    | (start, stop) :: rest ->
        JObj
          [
            ("range", Driver_lsp_pos.range_json text start stop);
            ("parent", build rest);
          ]
  in
  build ranges

let highlight_kind target text start_off =
  let toks = tokens target text |> with_prev_next in
  match
    List.find_opt
      (fun (_, (tok : T.t), _) -> tok.span.Span.start_off = start_off)
      toks
  with
  | None -> 1
  | Some (prev, _, next) ->
      let is_write =
        (match next with
          | Some
              {
                T.kind =
                  T.Punct
                    ( T.Eq | T.Plus_eq | T.Minus_eq | T.Star_eq | T.Slash_eq
                    | T.Percent_eq | T.Amp_eq | T.Pipe_eq | T.Caret_eq
                    | T.Shl_eq | T.Shr_eq );
                _;
              } ->
              true
          | _ -> false)
        ||
        match prev with
        | Some
            {
              T.kind =
                T.Keyword (T.Const | T.Var | T.Fn | T.Struct | T.Enum | T.Type);
              _;
            } ->
            true
        | _ -> false
      in
      if is_write then 3 else 2
