type section = {
  spath : string list;
  sspan : int * int;
  sname_span : int * int;
}

type entry = {
  esection : string list;
  ekey : string list;
  ekey_span : int * int;
  evalue_span : int * int;
  evalue : string option;
  espan : int * int;
}

type document = { sections : section list; entries : entry list }

let is_manifest_uri uri =
  let path = Driver_lsp_pos.path_of_uri uri in
  Filename.basename path = "va.toml"

let is_space c = c = ' ' || c = '\t' || c = '\r'

let is_bare_key c =
  (c >= 'a' && c <= 'z')
  || (c >= 'A' && c <= 'Z')
  || (c >= '0' && c <= '9')
  || c = '_' || c = '-'

(* Split a dotted key path into unquoted parts. Quoted parts keep
   their inner text; escapes are left as written, which is enough
   for the plain names manifests use. *)
let split_path text =
  let n = String.length text in
  let rec go i parts =
    let i = ref i in
    while !i < n && is_space text.[!i] do
      incr i
    done;
    if !i >= n then List.rev parts
    else
      let part, next =
        match text.[!i] with
        | ('"' | '\'') as q ->
            let start = !i + 1 in
            let j = ref start in
            while !j < n && text.[!j] <> q do
              if q = '"' && text.[!j] = '\\' then incr j;
              incr j
            done;
            (String.sub text start (!j - start), min n (!j + 1))
        | _ ->
            let start = !i in
            while !i < n && is_bare_key text.[!i] do
              incr i
            done;
            (String.sub text start (!i - start), !i)
      in
      let j = ref next in
      while !j < n && is_space text.[!j] do
        incr j
      done;
      if !j < n && text.[!j] = '.' then go (!j + 1) (part :: parts)
      else List.rev (part :: parts)
  in
  go 0 []

(* Net bracket depth of a chunk, ignoring strings and comments.
   Used to join multi-line arrays and inline tables. *)
let depth_delta text start stop =
  let depth = ref 0 in
  let i = ref start in
  while !i < stop do
    match text.[!i] with
    | '#' ->
        while !i < stop && text.[!i] <> '\n' do
          incr i
        done
    | ('"' | '\'') as q ->
        incr i;
        while !i < stop && text.[!i] <> q && text.[!i] <> '\n' do
          if q = '"' && text.[!i] = '\\' then incr i;
          incr i
        done;
        if !i < stop then incr i
    | '[' | '{' ->
        incr depth;
        incr i
    | ']' | '}' ->
        decr depth;
        incr i
    | _ -> incr i
  done;
  !depth

let trim_span text start stop =
  let a = ref start and b = ref stop in
  while !a < !b && is_space text.[!a] do
    incr a
  done;
  while !b > !a && (is_space text.[!b - 1] || text.[!b - 1] = '\n') do
    decr b
  done;
  (!a, !b)

(* First '=' at bracket depth zero outside strings, or -1. *)
let find_equals text start stop =
  let depth = ref 0 in
  let i = ref start in
  let found = ref (-1) in
  while !i < stop && !found < 0 do
    match text.[!i] with
    | '#' ->
        while !i < stop && text.[!i] <> '\n' do
          incr i
        done
    | ('"' | '\'') as q ->
        incr i;
        while !i < stop && text.[!i] <> q && text.[!i] <> '\n' do
          if q = '"' && text.[!i] = '\\' then incr i;
          incr i
        done;
        if !i < stop then incr i
    | '[' | '{' ->
        incr depth;
        incr i
    | ']' | '}' ->
        decr depth;
        incr i
    | '=' when !depth = 0 -> found := !i
    | _ -> incr i
  done;
  !found

let simple_string text (start, stop) =
  if stop - start >= 2 then
    match (text.[start], text.[stop - 1]) with
    | '"', '"' | '\'', '\'' ->
        Some (String.sub text (start + 1) (stop - start - 2))
    | _ -> None
  else None

let scan text =
  let n = String.length text in
  let sections = ref [] in
  let entries = ref [] in
  let current = ref [] in
  let pos = ref 0 in
  while !pos < n do
    (* One logical statement: physical lines joined while brackets
       stay open. *)
    let start = !pos in
    let stop = ref start in
    let depth = ref 0 in
    let first = ref true in
    while !stop < n && (!first || !depth > 0) do
      first := false;
      let line_end =
        match String.index_from_opt text !stop '\n' with
        | Some i -> i
        | None -> n
      in
      depth := !depth + depth_delta text !stop line_end;
      stop := min n (line_end + 1)
    done;
    let stmt_stop = !stop in
    pos := stmt_stop;
    let a, b = trim_span text start stmt_stop in
    if a < b && text.[a] <> '#' then
      if text.[a] = '[' then (
        (* Section header, possibly [[array]] or unterminated. *)
        let inner_start =
          if a + 1 < b && text.[a + 1] = '[' then a + 2 else a + 1
        in
        let inner_stop =
          let j = ref (b - 1) in
          while !j > inner_start && text.[!j] <> ']' do
            decr j
          done;
          if text.[!j] = ']' then !j else b
        in
        let name_span = trim_span text inner_start inner_stop in
        let path =
          split_path
            (String.sub text (fst name_span) (snd name_span - fst name_span))
        in
        current := path;
        sections :=
          { spath = path; sspan = (a, b); sname_span = name_span } :: !sections)
      else
        let eq = find_equals text a b in
        if eq >= 0 then
          let key_span = trim_span text a eq in
          (* Value ends before a trailing comment on its last line. *)
          let value_span = trim_span text (eq + 1) b in
          let key =
            split_path
              (String.sub text (fst key_span) (snd key_span - fst key_span))
          in
          if key <> [] then
            entries :=
              {
                esection = !current;
                ekey = key;
                ekey_span = key_span;
                evalue_span = value_span;
                evalue = simple_string text value_span;
                espan = (a, b);
              }
              :: !entries
  done;
  { sections = List.rev !sections; entries = List.rev !entries }

type context =
  | In_section_header of string list
  | Key_position of string list
  | Value_position of entry option * string list
  | Elsewhere of string list

let section_at doc offset =
  List.fold_left
    (fun acc s -> if fst s.sspan <= offset then s.spath else acc)
    [] doc.sections

let context_at text doc offset =
  let line_start, line_end = Driver_lsp_pos.line_bounds text offset in
  let a, _ = trim_span text line_start line_end in
  let section = section_at doc offset in
  if a < line_end && text.[a] = '[' && offset > a then
    let typed = String.sub text (a + 1) (max 0 (offset - a - 1)) in
    In_section_header (split_path typed)
  else
    let eq = find_equals text line_start line_end in
    if eq >= 0 && offset > eq then
      let entry =
        List.find_opt
          (fun e -> fst e.espan <= offset && offset <= snd e.espan + 1)
          doc.entries
      in
      Value_position (entry, section)
    else if eq < 0 || offset <= eq then Key_position section
    else Elsewhere section
