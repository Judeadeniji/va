(* Formatter (D-SYN-8): AST pretty-printer with a trivia-aware line
   formatter as fallback for constructs the AST cannot represent. *)

let line_format_source source =
  let trim s =
    let n = String.length s in
    let i = ref 0 in
    while !i < n && (s.[!i] = ' ' || s.[!i] = '\t' || s.[!i] = '\r') do
      incr i
    done;
    let j = ref n in
    while
      !j > !i && (s.[!j - 1] = ' ' || s.[!j - 1] = '\t' || s.[!j - 1] = '\r')
    do
      decr j
    done;
    String.sub s !i (!j - !i)
  in
  (* Split a line into (is_code, segment) pieces. *)
  let segments line =
    let n = String.length line in
    let rec go i acc =
      if i >= n then List.rev acc
      else if line.[i] = '"' then (
        let j = ref (i + 1) in
        while !j < n && line.[!j] <> '"' do
          if line.[!j] = '\\' then incr j;
          incr j
        done;
        let j = min n (!j + 1) in
        go j ((false, String.sub line i (j - i)) :: acc))
      else if line.[i] = '\'' then (
        let j = ref (i + 1) in
        while !j < n && line.[!j] <> '\'' do
          if line.[!j] = '\\' then incr j;
          incr j
        done;
        let j = min n (!j + 1) in
        go j ((false, String.sub line i (j - i)) :: acc))
      else if i + 1 < n && line.[i] = '/' && line.[i + 1] = '/' then
        List.rev ((false, String.sub line i (n - i)) :: acc)
      else if i + 1 < n && line.[i] = '/' && line.[i + 1] = '*' then (
        let j = ref (i + 2) in
        while !j + 1 < n && not (line.[!j] = '*' && line.[!j + 1] = '/') do
          incr j
        done;
        let j = min n (!j + 2) in
        go j ((false, String.sub line i (j - i)) :: acc))
      else
        let j = ref i in
        while
          !j < n
          && line.[!j] <> '"'
          && line.[!j] <> '\''
          && not
               (!j + 1 < n
               && line.[!j] = '/'
               && (line.[!j + 1] = '/' || line.[!j + 1] = '*'))
        do
          incr j
        done;
        go !j ((true, String.sub line i (!j - i)) :: acc)
    in
    go 0 []
  in
  let normalize_code s =
    let buf = Buffer.create (String.length s + 8) in
    let n = String.length s in
    let prev = ref ' ' in
    let i = ref 0 in
    let emit_space () =
      if Buffer.length buf > 0 then
        let last = Buffer.nth buf (Buffer.length buf - 1) in
        if last <> ' ' && last <> '(' && last <> '[' && last <> '#' then
          Buffer.add_char buf ' '
    in
    while !i < n do
      let c = s.[!i] in
      if c = ' ' || c = '\t' then (
        (* Collapse runs; spacing rules below re-add where needed. *)
        let j = ref !i in
        while !j < n && (s.[!j] = ' ' || s.[!j] = '\t') do
          incr j
        done;
        (if !j < n && Buffer.length buf > 0 then
           let next = s.[!j] in
           let last = Buffer.nth buf (Buffer.length buf - 1) in
           if
             last <> ' '
             && not
                  (List.mem next [ ','; ')'; ']'; '.'; '?'; ':' ]
                  || List.mem last [ '('; '['; '.'; '#'; '@' ])
           then Buffer.add_char buf ' ');
        i := !j)
      else if
        List.mem c [ '+'; '-'; '*'; '/'; '%'; '='; '<'; '>'; '&'; '|'; '^' ]
      then (
        (* Operator: space around, except unary/pointer/compound forms
           handled by looking at neighbours. *)
        let two = if !i + 1 < n then String.sub s !i 2 else String.make 1 c in
        let op, len =
          if
            List.mem two
              [
                "==";
                "!=";
                "<=";
                ">=";
                "&&";
                "||";
                "+=";
                "-=";
                "*=";
                "/=";
                "%=";
                "&=";
                "|=";
                "^=";
                "<<";
                ">>";
                "=>";
                "+%";
                "-%";
                "*%";
                "+|";
                "-|";
                "*|";
              ]
          then (two, 2)
          else (String.make 1 c, 1)
        in
        let last =
          if Buffer.length buf > 0 then Buffer.nth buf (Buffer.length buf - 1)
          else ' '
        in
        let unary_context =
          List.mem last [ '('; '['; ','; '='; ':'; ' '; '{'; '!' ]
        in
        if
          (c = '*' || c = '&' || c = '-' || c = '+')
          && unary_context
          && op = String.make 1 c
        then (
          if last = ':' || last = ',' then emit_space ();
          Buffer.add_string buf op)
        else (
          emit_space ();
          Buffer.add_string buf op;
          Buffer.add_char buf ' ');
        prev := c;
        i := !i + len)
      else if c = ',' then (
        Buffer.add_char buf ',';
        Buffer.add_char buf ' ';
        prev := c;
        incr i)
      else if c = ':' then (
        if !i + 1 < n && s.[!i + 1] = ':' then (
          Buffer.add_string buf "::";
          i := !i + 2)
        else (
          Buffer.add_string buf ": ";
          incr i);
        prev := c)
      else if c = '.' then (
        if !i + 2 < n && String.sub s !i 3 = "..." then (
          Buffer.add_string buf "...";
          i := !i + 3)
        else if !i + 1 < n && s.[!i + 1] = '.' then
          if !i + 2 < n && s.[!i + 2] = '=' then (
            Buffer.add_string buf "..=";
            i := !i + 3)
          else (
            Buffer.add_string buf "..";
            i := !i + 2)
        else (
          Buffer.add_char buf '.';
          incr i);
        prev := c)
      else if c = '{' then (
        emit_space ();
        Buffer.add_char buf '{';
        if !i + 1 < n && s.[!i + 1] <> '}' then Buffer.add_char buf ' ';
        prev := c;
        incr i)
      else if c = '}' then (
        (if Buffer.length buf > 0 then
           let last = Buffer.nth buf (Buffer.length buf - 1) in
           if last <> ' ' && last <> '{' then Buffer.add_char buf ' ');
        Buffer.add_char buf '}';
        prev := c;
        incr i)
      else if c = '(' || c = '[' then (
        Buffer.add_char buf c;
        prev := c;
        incr i)
      else if c = ')' || c = ']' then (
        Buffer.add_char buf c;
        prev := c;
        incr i)
      else (
        if
          Buffer.length buf > 0
          && Buffer.nth buf (Buffer.length buf - 1) = '}'
          && ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c = '_')
        then Buffer.add_char buf ' ';
        Buffer.add_char buf c;
        prev := c;
        incr i)
    done;
    trim (Buffer.contents buf)
  in
  let normalize_line line =
    segments line
    |> List.map (fun (is_code, seg) ->
        if is_code then normalize_code seg else seg)
    |> String.concat " " |> trim
    (* A space before a trailing comment is kept; remove space that
       normalization inserted before punctuation segments. *)
  in
  let brace_delta line =
    segments line
    |> List.fold_left
         (fun acc (is_code, seg) ->
           if not is_code then acc
           else
             String.fold_left
               (fun a c ->
                 if c = '{' then a + 1 else if c = '}' then a - 1 else a)
               acc seg)
         0
  in

  (* Wrap lines over the 100-column canonical width at the top-level
     commas of the first parenthesised group (parameter or argument
     lists), one item per line. Lines without such a group, and lines
     inside strings or comments, are left alone. *)
  let wrap_line indent line =
    if String.length (indent ^ line) <= 100 then indent ^ line
    else
      let n = String.length line in
      let rec find_open i =
        if i >= n then None
        else if line.[i] = '"' then
          let rec skip j =
            if j >= n then n
            else if line.[j] = '\\' then skip (j + 2)
            else if line.[j] = '"' then j + 1
            else skip (j + 1)
          in
          find_open (skip (i + 1))
        else if line.[i] = '(' then Some i
        else find_open (i + 1)
      in
      match find_open 0 with
      | None -> indent ^ line
      | Some open_i -> (
          let depth = ref 0 in
          let close_i = ref None in
          let commas = ref [] in
          let i = ref open_i in
          while !i < n && !close_i = None do
            (match line.[!i] with
            | '(' | '[' | '{' -> incr depth
            | ')' ->
                decr depth;
                if !depth = 0 then close_i := Some !i
            | ']' | '}' -> decr depth
            | ',' when !depth = 1 -> commas := !i :: !commas
            | '"' ->
                incr i;
                while !i < n && line.[!i] <> '"' do
                  if line.[!i] = '\\' then incr i;
                  incr i
                done
            | _ -> ());
            incr i
          done;
          match (!close_i, List.rev !commas) with
          | Some close_i, (_ :: _ as commas) ->
              let head = String.sub line 0 (open_i + 1) in
              let tail = String.sub line close_i (n - close_i) in
              let starts = (open_i + 1) :: List.map (fun c -> c + 1) commas in
              let stops = commas @ [ close_i ] in
              let items =
                List.map2
                  (fun a b -> trim (String.sub line a (b - a)))
                  starts stops
              in
              indent ^ head ^ "\n"
              ^ String.concat "\n"
                  (List.map (fun item -> indent ^ "    " ^ item ^ ",") items)
              ^ "\n" ^ indent ^ tail
          | _ -> indent ^ line)
  in
  let lines = String.split_on_char '\n' source in
  let depth = ref 0 in
  let paren_depth = ref 0 in
  let in_fence = ref false in
  let in_block_comment = ref 0 in
  let prev_continuation = ref false in
  let blank_run = ref 0 in
  let out =
    List.filter_map
      (fun line ->
        let trimmed = trim line in
        if !in_block_comment > 0 then (
          let rec scan i =
            if i + 1 < String.length trimmed then
              if trimmed.[i] = '/' && trimmed.[i + 1] = '*' then (
                incr in_block_comment;
                scan (i + 2))
              else if trimmed.[i] = '*' && trimmed.[i + 1] = '/' then (
                decr in_block_comment;
                scan (i + 2))
              else scan (i + 1)
          in
          scan 0;
          Some line)
        else if !in_fence then
          if String.length trimmed >= 3 && String.sub trimmed 0 3 = "```" then (
            in_fence := false;
            let indent = String.make (max 0 !depth * 4) ' ' in
            Some (indent ^ trimmed))
          else Some line
        else if trimmed = "" then (
          incr blank_run;
          if !blank_run > 1 then None else Some "")
        else (
          blank_run := 0;
          if String.length trimmed >= 3 && String.sub trimmed 0 3 = "```" then
            in_fence := true;
          List.iter
            (fun (is_code, seg) ->
              if not is_code then
                let rec scan i =
                  if i + 1 < String.length seg then
                    if seg.[i] = '/' && seg.[i + 1] = '*' then (
                      incr in_block_comment;
                      scan (i + 2))
                    else if seg.[i] = '*' && seg.[i + 1] = '/' then (
                      decr in_block_comment;
                      scan (i + 2))
                    else scan (i + 1)
                in
                scan 0)
            (segments trimmed);
          if !in_block_comment < 0 then in_block_comment := 0;
          let dedent =
            if String.length trimmed > 0 && trimmed.[0] = '}' then 1 else 0
          in
          let paren_dedent =
            if String.length trimmed > 0 && trimmed.[0] = ')' then 1 else 0
          in
          let indent =
            String.make
              ((max 0 (!depth - dedent + !paren_depth - paren_dedent) * 4)
              + if !prev_continuation then 4 else 0)
              ' '
          in
          let code_only =
            segments trimmed
            |> List.filter_map (fun (is_code, seg) ->
                if is_code then Some seg else None)
            |> String.concat "" |> trim
          in
          prev_continuation :=
            !paren_depth = 0
            && (match List.rev (segments trimmed) with
              | (true, _) :: _ -> true
              | _ -> false)
            && List.exists
                 (fun suffix -> String.ends_with ~suffix code_only)
                 [ "+"; "-"; "*"; "/"; "%"; "&&"; "||"; "=" ];
          depth := max 0 (!depth + brace_delta trimmed);
          paren_depth :=
            max 0
              (!paren_depth
              + String.fold_left
                  (fun a c ->
                    if c = '(' then a + 1 else if c = ')' then a - 1 else a)
                  0 trimmed);
          Some (wrap_line indent (normalize_line trimmed))))
      lines
  in
  let text = String.concat "\n" out in
  let text =
    let n = ref (String.length text) in
    while !n > 0 && text.[!n - 1] = '\n' do
      decr n
    done;
    String.sub text 0 !n
  in
  text ^ "\n"

let format_source source =
  match Va_syntax.Format.format_source Va_base.Target.default source with
  | Ok (Some formatted) -> formatted
  | Ok None -> line_format_source source
  | Error _ ->
      (* Invalid syntax: leave the source untouched. The fmt command
         reports the parse diagnostics before reaching here; the LSP
         formatting request becomes a no-op. *)
      source
