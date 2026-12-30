open Driver_lsp_json

(* Decode one UTF-8 code point at byte [i]. Returns (code point, byte
   length). Invalid bytes decode as a single replacement unit so a
   malformed buffer cannot wedge position conversion. *)
let decode text i =
  let n = String.length text in
  if i >= n then (0, 0)
  else
    let b0 = Char.code text.[i] in
    let cont j =
      if i + j < n then
        let b = Char.code text.[i + j] in
        if b >= 0x80 && b < 0xC0 then Some (b land 0x3F) else None
      else None
    in
    if b0 < 0x80 then (b0, 1)
    else if b0 >= 0xC2 && b0 < 0xE0 then
      match cont 1 with
      | Some c1 -> (((b0 land 0x1F) lsl 6) lor c1, 2)
      | None -> (0xFFFD, 1)
    else if b0 >= 0xE0 && b0 < 0xF0 then
      match (cont 1, cont 2) with
      | Some c1, Some c2 -> (((b0 land 0x0F) lsl 12) lor (c1 lsl 6) lor c2, 3)
      | _ -> (0xFFFD, 1)
    else if b0 >= 0xF0 && b0 < 0xF5 then
      match (cont 1, cont 2, cont 3) with
      | Some c1, Some c2, Some c3 ->
          (((b0 land 0x07) lsl 18) lor (c1 lsl 12) lor (c2 lsl 6) lor c3, 4)
      | _ -> (0xFFFD, 1)
    else (0xFFFD, 1)

let utf16_units cp = if cp > 0xFFFF then 2 else 1

let line_start_of text line =
  let n = String.length text in
  let rec go i l =
    if l >= line then i
    else if i >= n then n
    else if text.[i] = '\n' then go (i + 1) (l + 1)
    else go (i + 1) l
  in
  go 0 0

let offset_of_position text line character =
  let n = String.length text in
  let start = line_start_of text (max 0 line) in
  let rec go i units =
    if units >= character || i >= n || text.[i] = '\n' then i
    else
      let cp, len = decode text i in
      let width = utf16_units cp in
      (* A position inside a surrogate pair snaps to the code point. *)
      if units + width > character then i else go (i + len) (units + width)
  in
  go start 0

let position_of_offset text offset =
  let offset = max 0 (min offset (String.length text)) in
  let line = ref 0 in
  let line_start = ref 0 in
  for i = 0 to offset - 1 do
    if text.[i] = '\n' then (
      incr line;
      line_start := i + 1)
  done;
  let rec units i acc =
    if i >= offset then acc
    else
      let cp, len = decode text i in
      if i + len > offset then acc else units (i + len) (acc + utf16_units cp)
  in
  (!line, units !line_start 0)

(* A line-start index for converting many offsets in one document.
   [position_of_offset] rescans from byte zero, so converting every
   semantic token, inlay hint, or symbol range in a file was
   quadratic in the file size. Building the index is one pass; each
   lookup is a binary search plus the UTF-16 width of one line
   prefix. *)
type line_index = { text : string; starts : int array }

let line_index_of_text text =
  let starts = ref [ 0 ] in
  String.iteri (fun i c -> if c = '\n' then starts := (i + 1) :: !starts) text;
  { text; starts = Array.of_list (List.rev !starts) }

let position_of_offset_indexed index offset =
  let text = index.text in
  let offset = max 0 (min offset (String.length text)) in
  let starts = index.starts in
  let lo = ref 0 and hi = ref (Array.length starts - 1) in
  while !lo < !hi do
    let mid = (!lo + !hi + 1) / 2 in
    if starts.(mid) <= offset then lo := mid else hi := mid - 1
  done;
  let line = !lo in
  let rec units i acc =
    if i >= offset then acc
    else
      let cp, len = decode text i in
      if i + len > offset then acc else units (i + len) (acc + utf16_units cp)
  in
  (line, units starts.(line) 0)

let position_json_indexed index offset =
  let line, character = position_of_offset_indexed index offset in
  JObj
    [
      ("line", JNum (float_of_int line));
      ("character", JNum (float_of_int character));
    ]

let range_json_indexed index start_off end_off =
  JObj
    [
      ("start", position_json_indexed index start_off);
      ("end", position_json_indexed index (max start_off end_off));
    ]

let utf16_length text start stop =
  let stop = min stop (String.length text) in
  let rec go i acc =
    if i >= stop then acc
    else
      let cp, len = decode text i in
      if i + len > stop then acc + 1 else go (i + len) (acc + utf16_units cp)
  in
  go (max 0 start) 0

let position_json text offset =
  let line, character = position_of_offset text offset in
  JObj
    [
      ("line", JNum (float_of_int line));
      ("character", JNum (float_of_int character));
    ]

let range_json text start_off end_off =
  JObj
    [
      ("start", position_json text start_off);
      ("end", position_json text (max start_off end_off));
    ]

let is_word_char c =
  (c >= 'a' && c <= 'z')
  || (c >= 'A' && c <= 'Z')
  || (c >= '0' && c <= '9')
  || c = '_'

let word_at text offset =
  let n = String.length text in
  if n = 0 then None
  else
    let offset = max 0 (min offset n) in
    (* A cursor just past the last character of a word still counts. *)
    let probe =
      if offset < n && is_word_char text.[offset] then offset
      else if offset > 0 && is_word_char text.[offset - 1] then offset - 1
      else -1
    in
    if probe < 0 then None
    else
      let start = ref probe in
      while !start > 0 && is_word_char text.[!start - 1] do
        decr start
      done;
      let stop = ref probe in
      while !stop < n && is_word_char text.[!stop] do
        incr stop
      done;
      Some (String.sub text !start (!stop - !start), !start, !stop)

let chain_before text offset =
  (* Extend a chain backwards over [.member] steps. Spaces around the
     dot and the assert-present step in [maybe.?.x] still belong to
     the same chain. *)
  let rec extend acc start =
    let i = ref (start - 1) in
    while !i >= 0 && (text.[!i] = ' ' || text.[!i] = '\t') do
      decr i
    done;
    if !i >= 0 && text.[!i] = '.' then (
      decr i;
      while !i >= 0 && (text.[!i] = ' ' || text.[!i] = '\t') do
        decr i
      done;
      (* [recv.?.member]: step over the [?] and its dot too. *)
      if !i >= 1 && text.[!i] = '?' && text.[!i - 1] = '.' then i := !i - 2;
      if !i >= 0 && is_word_char text.[!i] then
        match word_at text !i with
        | Some (prev, prev_start, _) -> extend (prev :: acc) prev_start
        | None -> (acc, start)
      else (acc, start))
    else (acc, start)
  in
  match word_at text offset with
  | Some (word, start, _) -> extend [ word ] start
  | None ->
      (* Cursor right after a dot: the receiver chain ends at the dot. *)
      let offset = max 0 (min offset (String.length text)) in
      if offset > 0 && text.[offset - 1] = '.' then
        match word_at text (offset - 1) with
        | Some (word, start, stop) when stop = offset - 1 ->
            extend [ word ] start
        | _ -> ([], offset)
      else ([], offset)

let line_bounds text offset =
  let n = String.length text in
  let offset = max 0 (min offset n) in
  let start = ref offset in
  while !start > 0 && text.[!start - 1] <> '\n' do
    decr start
  done;
  let stop = ref offset in
  while !stop < n && text.[!stop] <> '\n' do
    incr stop
  done;
  (!start, !stop)

(* Percent-decode a URI path. VS Code sends file URIs percent-encoded
   (a space is %20, a Windows drive colon is %3A), and the plain text
   form names no file on disk, which silently broke every cross-file
   jump from a folder whose name needs encoding. *)
let percent_decode text =
  let hex_value c =
    if c >= '0' && c <= '9' then Char.code c - Char.code '0'
    else if c >= 'a' && c <= 'f' then Char.code c - Char.code 'a' + 10
    else if c >= 'A' && c <= 'F' then Char.code c - Char.code 'A' + 10
    else -1
  in
  let buf = Buffer.create (String.length text) in
  let rec go i =
    if i < String.length text then
      if
        text.[i] = '%'
        && i + 2 < String.length text
        && hex_value text.[i + 1] >= 0
        && hex_value text.[i + 2] >= 0
      then (
        Buffer.add_char buf
          (Char.chr ((hex_value text.[i + 1] * 16) + hex_value text.[i + 2]));
        go (i + 3))
      else (
        Buffer.add_char buf text.[i];
        go (i + 1))
  in
  go 0;
  Buffer.contents buf

let path_of_uri uri =
  if String.starts_with ~prefix:"file://" uri then
    let rest = percent_decode (String.sub uri 7 (String.length uri - 7)) in
    if String.starts_with ~prefix:"/" rest then
      (* file:///c:/path is a Windows drive path, not a rooted /c:. *)
      if
        String.length rest >= 3
        && rest.[2] = ':'
        && ((rest.[1] >= 'a' && rest.[1] <= 'z')
           || (rest.[1] >= 'A' && rest.[1] <= 'Z'))
      then String.sub rest 1 (String.length rest - 1)
      else rest
    else
      match String.index_opt rest '/' with
      | Some i ->
          let host = String.sub rest 0 i in
          if host = "" || host = "localhost" then
            String.sub rest i (String.length rest - i)
          else "//" ^ rest
      | None -> rest
  else uri

(* Collapse "." and ".." segments so a definition URI spells the file
   the way the editor already has it open, instead of carrying the
   ../../../ segments a relative standard library path arrives with. *)
let normalize_path path =
  let path = String.map (fun c -> if c = '\\' then '/' else c) path in
  let rooted = String.starts_with ~prefix:"/" path in
  let parts =
    List.fold_left
      (fun acc part ->
        match (part, acc) with
        | "", _ | ".", _ -> acc
        | "..", ".." :: _ -> ".." :: acc
        | "..", _ :: rest -> rest
        | "..", [] -> if rooted then [] else [ ".." ]
        | _ -> part :: acc)
      []
      (String.split_on_char '/' path)
    |> List.rev
  in
  (if String.starts_with ~prefix:"//" path then "//"
   else if rooted then "/"
   else "")
  ^ String.concat "/" parts

let uri_of_path path =
  let path = normalize_path path in
  let buf = Buffer.create (String.length path + 8) in
  Buffer.add_string buf "file://";
  (* A Windows drive path needs the third slash: file:///c:/path. *)
  if
    String.length path >= 2
    && path.[1] = ':'
    && ((path.[0] >= 'a' && path.[0] <= 'z')
       || (path.[0] >= 'A' && path.[0] <= 'Z'))
  then Buffer.add_char buf '/';
  String.iter
    (fun c ->
      let plain =
        (c >= 'a' && c <= 'z')
        || (c >= 'A' && c <= 'Z')
        || (c >= '0' && c <= '9')
        || List.mem c [ '/'; ':'; '-'; '_'; '.'; '~' ]
      in
      if plain then Buffer.add_char buf c
      else Buffer.add_string buf (Printf.sprintf "%%%02X" (Char.code c)))
    path;
  Buffer.contents buf

(* Workspace root paths from initialize params: rootUri, the legacy
   rootPath, and workspaceFolders. Non-file URIs are dropped. *)
let workspace_roots_of_params params =
  let uri_path value =
    Option.bind (Option.bind value as_string) (fun uri ->
        if String.starts_with ~prefix:"file://" uri then Some (path_of_uri uri)
        else None)
  in
  let folder_roots =
    match field "workspaceFolders" params with
    | Some (JArr folders) ->
        List.filter_map (fun folder -> uri_path (field "uri" folder)) folders
    | _ -> []
  in
  List.filter_map
    (fun root -> root)
    [
      uri_path (field "rootUri" params);
      Option.bind (field "rootPath" params) as_string;
    ]
  @ folder_roots

(* Apply a workspace/didChangeWorkspaceFolders notification: added
   folders join the roots, removed folders leave them. The editor
   sends this when a multi-root window gains or loses a folder, so
   standard library discovery follows the window instead of freezing
   at initialize. Non-file URIs are dropped, as at initialize. *)
let apply_workspace_folder_change roots params =
  let event = Option.value (field "event" params) ~default:JNull in
  let paths key =
    match field key event with
    | Some (JArr folders) ->
        List.filter_map
          (fun folder ->
            Option.bind
              (Option.bind (field "uri" folder) as_string)
              (fun uri ->
                if String.starts_with ~prefix:"file://" uri then
                  Some (path_of_uri uri)
                else None))
          folders
    | _ -> []
  in
  let removed = paths "removed" in
  let kept = List.filter (fun root -> not (List.mem root removed)) roots in
  kept @ List.filter (fun root -> not (List.mem root kept)) (paths "added")
