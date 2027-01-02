open Va_base
module D = Format_doc

let ( ^^ ) = D.( ^^ )

exception Unrepresentable

type comment_kind = Line | Block | Doc_line | Doc_block

type comment = {
  kind : comment_kind;
  text : string;
  start : int;
  end_ : int;
  line : int;
}

type state = {
  source : string;
  shebang : string option;
  comments : comment array;
  mutable next : int;
  mutable no_block : bool;
  line_starts : int array;
}

type ty_ctx = Ty_top | Ty_member | Ty_prefix

type printers = {
  expr : state -> ctx:int -> Ast.expr -> D.t;
  block : state -> force:bool -> Ast.block -> D.t;
  item : state -> Ast.item -> D.t;
  ty : state -> ctx:ty_ctx -> Ast.ty -> D.t;
}

let is_doc c =
  match c.kind with Doc_line | Doc_block -> true | Line | Block -> false

let has_at source i needle =
  let n = String.length needle in
  i + n <= String.length source && String.sub source i n = needle

let normalize_newlines s =
  let buf = Buffer.create (String.length s) in
  let rec go i =
    if i < String.length s then
      if s.[i] = '\r' && i + 1 < String.length s && s.[i + 1] = '\n' then (
        Buffer.add_char buf '\n';
        go (i + 2))
      else (
        Buffer.add_char buf s.[i];
        go (i + 1))
  in
  go 0;
  Buffer.contents buf

let trim_end s =
  let j = ref (String.length s) in
  while
    !j > 0 && (s.[!j - 1] = ' ' || s.[!j - 1] = '\t' || s.[!j - 1] = '\r')
  do
    decr j
  done;
  String.sub s 0 !j

(* Scan every comment, skipping literal lexemes so comment markers inside
   strings are not mistaken for trivia. The source has already parsed, so
   literals are well-formed; the scanner still stays total on bad input. *)
let scan source =
  let len = String.length source in
  let shebang, start =
    if has_at source 0 "#!" then
      let rec eol i =
        if i >= len || source.[i] = '\n' then i else eol (i + 1)
      in
      let stop = eol 0 in
      (Some (trim_end (String.sub source 0 stop)), min len (stop + 1))
    else (None, 0)
  in
  let line_starts =
    let starts = ref [ 0 ] in
    String.iteri
      (fun i c -> if c = '\n' then starts := (i + 1) :: !starts)
      source;
    Array.of_list (List.rev !starts)
  in
  let line_of off =
    let lo = ref 0 in
    let hi = ref (Array.length line_starts - 1) in
    while !lo < !hi do
      let mid = (!lo + !hi + 1) / 2 in
      if line_starts.(mid) <= off then lo := mid else hi := mid - 1
    done;
    !lo
  in
  let comments = ref [] in
  let add kind start end_ =
    let raw = String.sub source start (end_ - start) in
    let text =
      match kind with
      | Line | Doc_line -> trim_end raw
      | Block | Doc_block -> normalize_newlines raw
    in
    comments := { kind; text; start; end_; line = line_of start } :: !comments
  in
  let skip_delimited i quote escapes =
    let rec go i =
      if i >= len then len
      else if source.[i] = quote then i + 1
      else if source.[i] = '\n' then i
      else if escapes && source.[i] = '\\' then go (min len (i + 2))
      else go (i + 1)
    in
    go i
  in
  let block_comment_end i =
    let rec go i depth =
      if i >= len then len
      else if has_at source i "/*" then go (i + 2) (depth + 1)
      else if has_at source i "*/" then
        if depth = 1 then i + 2 else go (i + 2) (depth - 1)
      else go (i + 1) depth
    in
    go (i + 2) 1
  in
  let is_ident_char c =
    (c >= 'a' && c <= 'z')
    || (c >= 'A' && c <= 'Z')
    || (c >= '0' && c <= '9')
    || c = '_'
  in
  let rec loop i =
    if i < len then
      match source.[i] with
      | '/' when has_at source i "///" && not (has_at source i "////") ->
          (* [skip_delimited] stops after the newline; a comment's
             [end_] is at its newline, as for plain line comments, so
             blank-line detection between a doc block and what follows
             counts both newlines. *)
          let stop = skip_delimited (i + 3) '\n' false in
          let stop =
            if stop > i && source.[stop - 1] = '\n' then stop - 1 else stop
          in
          add Doc_line i stop;
          loop stop
      | '/' when has_at source i "//" ->
          let rec eol j =
            if j >= len || source.[j] = '\n' then j else eol (j + 1)
          in
          let stop = eol (i + 2) in
          add Line i stop;
          loop stop
      | '/' when has_at source i "/**" && not (has_at source i "/**/") ->
          let stop = block_comment_end i in
          add Doc_block i stop;
          loop stop
      | '/' when has_at source i "/*" ->
          let stop = block_comment_end i in
          add Block i stop;
          loop stop
      | '"' -> loop (skip_delimited (i + 1) '"' true)
      | '\'' -> loop (skip_delimited (i + 1) '\'' true)
      | '`' when has_at source i "```" ->
          let rec go j =
            if j + 2 >= len then len
            else if has_at source j "```" then j + 3
            else go (j + 1)
          in
          loop (go (i + 3))
      | c when is_ident_char c ->
          let rec go j =
            if j < len && is_ident_char source.[j] then go (j + 1) else j
          in
          let stop = go i in
          if
            stop = i + 1
            && source.[i] = 'r'
            && stop < len
            && source.[stop] = '"'
          then loop (skip_delimited (stop + 1) '"' false)
          else loop stop
      | _ -> loop (i + 1)
  in
  loop start;
  (shebang, Array.of_list (List.rev !comments), line_starts)

let make source =
  let shebang, comments, line_starts = scan source in
  { source; shebang; comments; next = 0; no_block = false; line_starts }

let shebang st = st.shebang
let no_block st = st.no_block

let with_no_block st build =
  let saved = st.no_block in
  st.no_block <- true;
  match D.force (build ()) with
  | doc ->
      st.no_block <- saved;
      doc
  | exception exn ->
      st.no_block <- saved;
      raise exn

let char_at st i =
  if i >= 0 && i < String.length st.source then Some st.source.[i] else None

let starts_with_at st i needle = has_at st.source i needle

let line_of st off =
  let lo = ref 0 in
  let hi = ref (Array.length st.line_starts - 1) in
  while !lo < !hi do
    let mid = (!lo + !hi + 1) / 2 in
    if st.line_starts.(mid) <= off then lo := mid else hi := mid - 1
  done;
  !lo

let peek_comment st =
  if st.next < Array.length st.comments then Some st.comments.(st.next)
  else None

let has_comment_before st off =
  match peek_comment st with Some c -> c.start < off | None -> false

let take_before st off =
  let rec go acc =
    match peek_comment st with
    | Some c when c.start < off ->
        st.next <- st.next + 1;
        go (c :: acc)
    | _ -> List.rev acc
  in
  go []

let inline_fragment comments =
  D.concat
    (List.map
       (fun c ->
         match c.kind with
         | Line | Doc_line -> D.text c.text ^^ D.hardline
         | Block | Doc_block -> D.text c.text ^^ D.text " ")
       comments)

let inline_before st off =
  D.defer (fun () -> inline_fragment (take_before st off))

let leading_fragment comments =
  D.concat (List.map (fun c -> D.text c.text ^^ D.hardline) comments)

let leading_before st off =
  D.defer (fun () -> leading_fragment (take_before st off))

let blank_between st a b =
  if b <= a then false
  else
    let rec go i newlines =
      if i >= b then newlines >= 2
      else
        match st.source.[i] with
        | '\n' -> if newlines >= 1 then true else go (i + 1) 1
        | ' ' | '\t' | '\r' -> go (i + 1) newlines
        | _ -> go (i + 1) 0
    in
    go a 0

(* Split [comments] into those trailing the previous element (same line,
   not doc comments) and the rest. *)
let split_trailing st prev_end comments =
  match prev_end with
  | None -> ([], comments)
  | Some prev_end ->
      let prev_line = line_of st (max 0 (prev_end - 1)) in
      let rec go acc = function
        | c :: rest when c.line = prev_line && not (is_doc c) ->
            go (c :: acc) rest
        | rest -> (List.rev acc, rest)
      in
      go [] comments

let trailing_fragment comments =
  D.concat
    (List.map
       (fun c ->
         D.text " " ^^ D.text c.text
         ^^
         match c.kind with
         | Line | Doc_line -> D.hardline
         | Block | Doc_block -> D.empty)
       comments)

type elem = { start : int; end_ : int; build : unit -> D.t }

let rec seq st ~close_off elems =
  D.defer (fun () -> seq_now st ~close_off elems)

and seq_now st ~close_off elems =
  let docs = ref [] in
  let prev_end = ref None in
  let attach_trailing comments =
    match (!docs, comments) with
    | last :: rest, _ :: _ ->
        docs := (last ^^ trailing_fragment comments) :: rest
    | _ -> ()
  in
  let leading_with_blanks prev (comments : comment list) elem_start =
    let rec go prev acc (comments : comment list) =
      match comments with
      | [] ->
          let blank =
            match prev with
            | Some p -> blank_between st p elem_start
            | None -> false
          in
          List.rev (if blank then D.blankline :: acc else acc)
      | c :: rest ->
          let blank =
            match prev with
            | Some p -> blank_between st p c.start
            | None -> false
          in
          let acc = if blank then D.blankline :: acc else acc in
          go (Some c.end_) ((D.text c.text ^^ D.hardline) :: acc) rest
    in
    D.concat (go prev [] comments)
  in
  List.iter
    (fun elem ->
      let comments = take_before st elem.start in
      let trailing, leading = split_trailing st !prev_end comments in
      attach_trailing trailing;
      let gap_start =
        match List.rev trailing with
        | last :: _ -> Some last.end_
        | [] -> !prev_end
      in
      let fragment =
        leading_with_blanks gap_start leading elem.start
        ^^ D.force (elem.build ())
      in
      docs := fragment :: !docs;
      prev_end := Some elem.end_)
    elems;
  let comments = take_before st close_off in
  let trailing, leading = split_trailing st !prev_end comments in
  attach_trailing trailing;
  let gap_start =
    match List.rev trailing with last :: _ -> Some last.end_ | [] -> !prev_end
  in
  (match leading with
  | [] -> ()
  | _ ->
      (* Closing comments: own lines after the last element. The final
         hardline of [leading_with_blanks] is dropped by ending the
         fragment at the last comment instead. *)
      let rec go prev acc (comments : comment list) =
        match comments with
        | [] -> List.rev acc
        | c :: rest ->
            let blank =
              match prev with
              | Some p -> blank_between st p c.start
              | None -> false
            in
            let sep =
              match acc with
              | [] -> if blank then D.blankline else D.empty
              | _ -> if blank then D.blankline else D.hardline
            in
            go (Some c.end_) ((sep ^^ D.text c.text) :: acc) rest
      in
      docs := D.concat (go gap_start [] leading) :: !docs);
  match List.rev !docs with
  | [] -> D.empty
  | first :: rest ->
      List.fold_left (fun acc doc -> acc ^^ D.hardline ^^ doc) first rest

let rec comma_list st ~open_ ~close ~pad ?(first_inline = false) ~after_off
    ~close_char elems =
  D.defer (fun () ->
      comma_list_now st ~open_ ~close ~pad ~first_inline ~after_off ~close_char
        elems)

and comma_list_now st ~open_ ~close ~pad ~first_inline ~after_off ~close_char
    elems =
  let sep = if pad then D.line else D.softline in
  let rec build_elems prev_end = function
    | [] -> ([], prev_end)
    | elem :: rest ->
        let leading = take_before st elem.start in
        let doc = inline_fragment leading ^^ D.force (elem.build ()) in
        let comments =
          match rest with next :: _ -> take_before st next.start | [] -> []
        in
        let trailing, _leading_next =
          split_trailing st (Some elem.end_) comments
        in
        (* Comments that are not trailing belong to the next element;
           put them back by rewinding the queue. *)
        st.next <- st.next - (List.length comments - List.length trailing);
        let comma =
          match rest with
          | [] -> D.if_break (D.text ",") D.empty
          | _ -> D.text ","
        in
        let doc = doc ^^ comma ^^ trailing_fragment trailing in
        let docs, last_end = build_elems (Some elem.end_) rest in
        (doc :: docs, last_end)
  in
  let docs, last_end = build_elems None elems in
  (* Closing comments: before the closing bracket in the source. *)
  let gap_start = match last_end with Some e -> e | None -> after_off in
  let rec take_closing gap_start acc =
    match peek_comment st with
    | Some c ->
        let rec has_close i =
          i < c.start && (st.source.[i] = close_char || has_close (i + 1))
        in
        if has_close gap_start then List.rev acc
        else (
          st.next <- st.next + 1;
          take_closing c.end_ (c :: acc))
    | None -> List.rev acc
  in
  let closing = take_closing gap_start [] in
  let trailing, own_line =
    match last_end with
    | Some _ -> split_trailing st last_end closing
    | None -> ([], closing)
  in
  let docs =
    match (docs, trailing) with
    | _ :: _, _ :: _ ->
        let rec attach = function
          | [ last ] -> [ last ^^ trailing_fragment trailing ]
          | doc :: rest -> doc :: attach rest
          | [] -> []
        in
        attach docs
    | _ -> docs
  in
  let closing_doc =
    match own_line with
    | [] -> D.empty
    | _ -> D.concat (List.map (fun c -> D.hardline ^^ D.text c.text) own_line)
  in
  match docs with
  | [] ->
      if own_line = [] then D.text open_ ^^ D.text close
      else D.text open_ ^^ D.indent closing_doc ^^ D.hardline ^^ D.text close
  | first :: rest ->
      let joined =
        List.fold_left (fun acc doc -> acc ^^ D.line ^^ doc) first rest
      in
      if first_inline then
        D.group
          (D.text open_ ^^ D.text " "
          ^^ D.indent (joined ^^ closing_doc)
          ^^ sep ^^ D.text close)
      else
        D.group
          (D.text open_
          ^^ D.indent (sep ^^ joined ^^ closing_doc)
          ^^ sep ^^ D.text close)
