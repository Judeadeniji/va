type t =
  | Empty
  | Text of string
  | Concat of t list
  | Line
  | Softline
  | Hardline
  | Blankline
  | Indent of t
  | Group of t
  | If_break of t * t

let empty = Empty
let text s = if s = "" then Empty else Text s
let concat docs = Concat docs
let ( ^^ ) a b = Concat [ a; b ]
let line = Line
let softline = Softline
let hardline = Hardline
let blankline = Blankline
let indent doc = Indent doc
let group doc = Group doc
let if_break broken flat = If_break (broken, flat)

type mode = Flat | Break

(* Width in Unicode scalars, not bytes. *)
let scalar_width s =
  let width = ref 0 in
  String.iter
    (fun c ->
      if Char.code c land 0xC0 <> 0x80 then incr width)
    s;
  !width

(* Does [stack] fit in [width] columns before the next hard break?
   Entries tagged [in_group] belong to the group being measured: a hard
   break or verbatim newline inside it means the group cannot be flat,
   while one in the following content simply ends the measured line. *)
let rec fits width stack =
  if width < 0 then false
  else
    match stack with
    | [] -> true
    | (_, _, Empty) :: rest -> fits width rest
    | (in_group, _, Text s) :: rest -> (
        match String.index_opt s '\n' with
        | None -> fits (width - scalar_width s) rest
        | Some i ->
            if in_group then false
            else width >= scalar_width (String.sub s 0 i))
    | (in_group, mode, Concat docs) :: rest ->
        fits width (List.map (fun d -> (in_group, mode, d)) docs @ rest)
    | (in_group, mode, Indent doc) :: rest ->
        fits width ((in_group, mode, doc) :: rest)
    | (in_group, _, Group doc) :: rest ->
        fits width ((in_group, Flat, doc) :: rest)
    | (in_group, mode, If_break (broken, flat)) :: rest ->
        let doc = match mode with Flat -> flat | Break -> broken in
        fits width ((in_group, mode, doc) :: rest)
    | (_, Flat, Line) :: rest -> fits (width - 1) rest
    | (_, Break, Line) :: _ -> true
    | (_, Flat, Softline) :: rest -> fits width rest
    | (_, Break, Softline) :: _ -> true
    | (in_group, _, (Hardline | Blankline)) :: _ -> not in_group

let render ~width doc =
  let buf = Buffer.create 4096 in
  let col = ref 0 in
  (* Indentation owed at the start of the current line, emitted lazily
     so blank lines stay empty. [None] means mid-line. *)
  let pending = ref (Some 0) in
  let emit_text s =
    (match !pending with
    | Some n ->
        if s <> "" then (
          Buffer.add_string buf (String.make n ' ');
          col := n;
          pending := None)
    | None -> ());
    Buffer.add_string buf s;
    match String.rindex_opt s '\n' with
    | None -> col := !col + scalar_width s
    | Some i ->
        let tail = String.sub s (i + 1) (String.length s - i - 1) in
        if tail = "" then (
          col := 0;
          pending := Some 0)
        else col := scalar_width tail
  in
  let newline indent =
    Buffer.add_char buf '\n';
    col := 0;
    pending := Some indent
  in
  let rec go stack =
    match stack with
    | [] -> ()
    | (_, _, Empty) :: rest -> go rest
    | (_, _, Text s) :: rest ->
        emit_text s;
        go rest
    | (indent, mode, Concat docs) :: rest ->
        go (List.map (fun d -> (indent, mode, d)) docs @ rest)
    | (indent, mode, Indent doc) :: rest ->
        go ((indent + 4, mode, doc) :: rest)
    | (indent, _, Group doc) :: rest ->
        let measured =
          (true, Flat, doc)
          :: List.map (fun (i, m, d) -> (false, m, d)) rest
        in
        let current = match !pending with Some n -> n | None -> !col in
        let mode =
          if fits (width - current) measured then Flat else Break
        in
        go ((indent, mode, doc) :: rest)
    | (indent, mode, If_break (broken, flat)) :: rest ->
        let doc = match mode with Flat -> flat | Break -> broken in
        go ((indent, mode, doc) :: rest)
    | (indent, Flat, Line) :: rest ->
        emit_text " ";
        go rest
    | (indent, Break, Line) :: rest ->
        (match !pending with
        | Some _ -> pending := Some indent
        | None -> newline indent);
        go rest
    | (_, Flat, Softline) :: rest -> go rest
    | (indent, Break, Softline) :: rest ->
        (match !pending with
        | Some _ -> pending := Some indent
        | None -> newline indent);
        go rest
    | (indent, _, Hardline) :: rest ->
        newline indent;
        go rest
    | (indent, _, Blankline) :: rest ->
        Buffer.add_char buf '\n';
        newline indent;
        go rest
  in
  go [ (0, Break, doc) ];
  Buffer.contents buf
