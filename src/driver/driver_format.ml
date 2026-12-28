(* Formatter (D-TOO-6): trivia-aware line formatter. *)

let format_source source =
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
        if !j < n && Buffer.length buf > 0 then (
          let next = s.[!j] in
          let last = Buffer.nth buf (Buffer.length buf - 1) in
          if
            last <> ' '
            && not
                 (List.mem next [ ','; ')'; ']'; '.'; '?'; ':' ]
                 || List.mem last [ '('; '['; '.'; '#'; '@' ])
          then Buffer.add_char buf ' ';
          i := !j))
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
  let lines = String.split_on_char '\n' source in
  let depth = ref 0 in
  let in_fence = ref false in
  let blank_run = ref 0 in
  let out =
    List.filter_map
      (fun line ->
        let trimmed = trim line in
        if !in_fence then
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
          let dedent =
            if String.length trimmed > 0 && trimmed.[0] = '}' then 1 else 0
          in
          let indent = String.make (max 0 (!depth - dedent) * 4) ' ' in
          depth := max 0 (!depth + brace_delta trimmed);
          Some (indent ^ normalize_line trimmed)))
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
