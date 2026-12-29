open Va_base
open Driver_lsp_json
module T = Va_syntax.Token

let edit_json text start stop new_text =
  JObj
    [
      ("range", Driver_lsp_pos.range_json text start stop);
      ("newText", JStr new_text);
    ]

(* Byte offset of the start of each line, plus the end of text as a
   final sentinel so line [n] of an [n]-line split still resolves. *)
let line_starts text =
  let starts = ref [ 0 ] in
  String.iteri (fun i c -> if c = '\n' then starts := (i + 1) :: !starts) text;
  Array.of_list (List.rev !starts)

let range_edits ~format_source text (range_start, range_stop) =
  let formatted = format_source text in
  if formatted = text then []
  else
    let orig = Array.of_list (String.split_on_char '\n' text) in
    let next = Array.of_list (String.split_on_char '\n' formatted) in
    let n = Array.length orig and m = Array.length next in
    let prefix = ref 0 in
    while !prefix < n && !prefix < m && orig.(!prefix) = next.(!prefix) do
      incr prefix
    done;
    let suffix = ref 0 in
    while
      !suffix < n - !prefix
      && !suffix < m - !prefix
      && orig.(n - 1 - !suffix) = next.(m - 1 - !suffix)
    do
      incr suffix
    done;
    let changed_lo = !prefix and changed_hi = n - !suffix in
    (* Lines the selection touches. A selection ending at column 0
       does not include that last line. *)
    let req_lo, _ = Driver_lsp_pos.position_of_offset text range_start in
    let req_hi =
      let line, character = Driver_lsp_pos.position_of_offset text range_stop in
      if character = 0 && range_stop > range_start then line - 1 else line
    in
    let intersects =
      if changed_lo = changed_hi then
        (* Pure insertion at a line boundary. *)
        req_lo <= changed_lo && changed_lo <= req_hi + 1
      else changed_lo <= req_hi && req_lo < changed_hi
    in
    if not intersects then []
    else
      let starts = line_starts text in
      let start_off =
        if changed_lo < Array.length starts then starts.(changed_lo)
        else String.length text
      in
      let stop_off =
        if changed_hi < Array.length starts then starts.(changed_hi)
        else String.length text
      in
      let replacement_lines =
        Array.sub next changed_lo (m - !suffix - changed_lo) |> Array.to_list
      in
      let new_text =
        if changed_hi >= n then String.concat "\n" replacement_lines
        else String.concat "" (List.map (fun l -> l ^ "\n") replacement_lines)
      in
      [ edit_json text start_off stop_off new_text ]

(* Bracket depth from lexer tokens, so braces inside strings and
   comments never count. Only tokens starting before [limit] count,
   which lets the closing brace being dedented exclude itself. *)
let depth_before target text limit =
  Driver_lsp_scan.tokens target text
  |> List.fold_left
       (fun depth (tok : T.t) ->
         if tok.span.Span.start_off >= limit then depth
         else
           match tok.kind with
           | T.Punct (T.LBrace | T.LParen | T.LBracket) -> depth + 1
           | T.Punct (T.RBrace | T.RParen | T.RBracket) -> max 0 (depth - 1)
           | T.Attribute_open -> depth + 1
           | _ -> depth)
       0

let last_token_before target text limit =
  Driver_lsp_scan.tokens target text
  |> List.fold_left
       (fun acc (tok : T.t) ->
         if tok.span.Span.start_off < limit then Some tok else acc)
       None

(* Typing inside a string or comment must not reindent anything. *)
let inside_string_or_comment target text offset =
  let in_span (start, stop) = start < offset && offset < stop in
  List.exists in_span (Driver_lsp_scan.comments target text)
  || Driver_lsp_scan.tokens target text
     |> List.exists (fun (tok : T.t) ->
         match tok.kind with
         | T.Literal T.String ->
             in_span (tok.span.Span.start_off, tok.span.Span.end_off)
         | _ -> false)

let is_space c = c = ' ' || c = '\t' || c = '\r'

let on_type_edits target text offset ~ch ~tab_size ~insert_spaces =
  let n = String.length text in
  let offset = max 0 (min offset n) in
  let unit =
    if insert_spaces then String.make (max 1 (min 16 tab_size)) ' ' else "\t"
  in
  let indent level =
    String.concat "" (List.init (max 0 level) (fun _ -> unit))
  in
  if inside_string_or_comment target text offset then []
  else
    match ch with
    | "\n" ->
        let line_start, line_stop = Driver_lsp_pos.line_bounds text offset in
        let before_cursor = String.sub text line_start (offset - line_start) in
        if not (String.for_all is_space before_cursor) then []
        else
          let rest_start = ref offset in
          while !rest_start < line_stop && is_space text.[!rest_start] do
            incr rest_start
          done;
          let rest = String.sub text !rest_start (line_stop - !rest_start) in
          let depth = depth_before target text line_start in
          let starts_with_closer =
            String.length rest > 0
            && (rest.[0] = '}' || rest.[0] = ')' || rest.[0] = ']')
          in
          if starts_with_closer && rest = "}" then
            (* Enter between a brace pair: the cursor line takes the
               inner indent and the closing brace drops to its own
               line at the outer indent. Only when the previous
               token really is the opening brace; a lone closing
               brace after other code just dedents below. *)
            match last_token_before target text line_start with
            | Some { T.kind = T.Punct T.LBrace; _ } ->
                [
                  edit_json text line_start !rest_start
                    (indent depth ^ "\n" ^ indent (depth - 1));
                ]
            | _ ->
                let wanted = indent (depth - 1) in
                if before_cursor = wanted then []
                else [ edit_json text line_start offset wanted ]
          else
            let level =
              if starts_with_closer then depth - 1
              else
                match last_token_before target text line_start with
                | Some { T.kind = T.Punct T.Fat_arrow; _ } -> depth + 1
                | _ -> depth
            in
            let wanted = indent level in
            if before_cursor = wanted then []
            else [ edit_json text line_start offset wanted ]
    | "}" ->
        (* The position sits just after the typed brace. *)
        if offset = 0 || text.[offset - 1] <> '}' then []
        else
          let brace = offset - 1 in
          let line_start, _ = Driver_lsp_pos.line_bounds text brace in
          let before_brace = String.sub text line_start (brace - line_start) in
          if not (String.for_all is_space before_brace) then []
          else
            let wanted = indent (depth_before target text brace - 1) in
            if before_brace = wanted then []
            else [ edit_json text line_start brace wanted ]
    | _ -> []
