open Va_base
module A = Va_syntax.Ast
open Driver_lsp_json

(* Shared edit and action shapes for code actions. Edits are byte
   offsets into the document text; conversion to LSP ranges happens
   once, here. *)

type edit = { estart : int; estop : int; enew : string }

let insert offset text = { estart = offset; estop = offset; enew = text }
let replace start stop text = { estart = start; estop = stop; enew = text }

let edit_json text edit =
  JObj
    [
      ("range", Driver_lsp_pos.range_json text edit.estart edit.estop);
      ("newText", JStr edit.enew);
    ]

let diagnostic_json text (d : Diagnostic.t) =
  JObj
    [
      ( "range",
        Driver_lsp_pos.range_json text d.span.Span.start_off d.span.Span.end_off
      );
      ( "severity",
        JNum
          (match d.severity with
          | Diagnostic.Error -> 1.0
          | Diagnostic.Warning -> 2.0
          | Diagnostic.Note -> 3.0
          | Diagnostic.Help -> 4.0) );
      ("code", JStr d.code);
      ("source", JStr "va");
      ("message", JStr d.message);
    ]

let action_json ~uri ~text ~title ~kind ?diagnostic ?(preferred = false) edits =
  JObj
    ([ ("title", JStr title); ("kind", JStr kind) ]
    @ (match diagnostic with
      | Some d -> [ ("diagnostics", JArr [ diagnostic_json text d ]) ]
      | None -> [])
    @ (if preferred then [ ("isPreferred", JBool true) ] else [])
    @ [
        ( "edit",
          JObj
            [
              ("changes", JObj [ (uri, JArr (List.map (edit_json text) edits)) ]);
            ] );
      ])

(* Apply non-overlapping edits, for probing whether a refactor keeps
   the file typechecking before it is offered. [None] on overlap. *)
let apply_edits text edits =
  let sorted =
    List.sort (fun a b -> compare (a.estart, a.estop) (b.estart, b.estop)) edits
  in
  let rec overlaps = function
    | a :: (b :: _ as rest) -> a.estop > b.estart || overlaps rest
    | _ -> false
  in
  if overlaps sorted then None
  else
    let buffer = Buffer.create (String.length text + 64) in
    let rec go pos = function
      | [] -> Buffer.add_substring buffer text pos (String.length text - pos)
      | edit :: rest ->
          Buffer.add_substring buffer text pos (edit.estart - pos);
          Buffer.add_string buffer edit.enew;
          go edit.estop rest
    in
    go 0 sorted;
    Some (Buffer.contents buffer)

let line_start text offset =
  let rec back i = if i > 0 && text.[i - 1] <> '\n' then back (i - 1) else i in
  back (max 0 (min offset (String.length text)))

let line_end text offset =
  let n = String.length text in
  let rec forward i =
    if i < n && text.[i] <> '\n' then forward (i + 1) else i
  in
  forward (max 0 (min offset n))

let indent_of text offset =
  let start = line_start text offset in
  let rec scan i =
    if i < String.length text && (text.[i] = ' ' || text.[i] = '\t') then
      scan (i + 1)
    else i
  in
  String.sub text start (scan start - start)

(* The span deleting whole lines from [start] to [stop], including
   the trailing newline, and any doc comment or attribute lines
   directly above [start] when [with_leading] holds. Only deletes
   when the span starts its line apart from indentation, so a
   declaration sharing a line with other code is never half-removed. *)
let delete_lines_span text ~with_leading start stop =
  let first = line_start text start in
  let before = String.sub text first (start - first) in
  if String.trim before <> "" then None
  else
    let first =
      if not with_leading then first
      else
        let rec up pos =
          if pos = 0 then pos
          else
            let prev_end = pos - 1 in
            let prev_start = line_start text prev_end in
            let line =
              String.trim (String.sub text prev_start (prev_end - prev_start))
            in
            if
              String.starts_with ~prefix:"///" line
              || String.starts_with ~prefix:"/**" line
              || String.starts_with ~prefix:"* " line
              || String.starts_with ~prefix:"*/" line
              || String.starts_with ~prefix:"#[" line
            then up prev_start
            else pos
        in
        up first
    in
    let last = line_end text stop in
    let last = if last < String.length text then last + 1 else last in
    Some (first, last)

let overlaps (lo, hi) start stop = start <= hi && lo <= stop

let slice text start stop =
  let start = max 0 (min start (String.length text)) in
  let stop = max start (min stop (String.length text)) in
  String.sub text start (stop - start)

let is_ident text =
  text <> ""
  && (let c = text.[0] in
      (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c = '_')
  && String.for_all Driver_lsp_pos.is_word_char text

(* Levenshtein distance, for typo suggestions. *)
let distance a b =
  let la = String.length a and lb = String.length b in
  let row = Array.init (lb + 1) (fun j -> j) in
  for i = 1 to la do
    let prev = row.(0) in
    row.(0) <- i;
    let prev = ref prev in
    for j = 1 to lb do
      let cost = if a.[i - 1] = b.[j - 1] then 0 else 1 in
      let next = min (min (row.(j) + 1) (row.(j - 1) + 1)) (!prev + cost) in
      prev := row.(j);
      row.(j) <- next
    done
  done;
  row.(lb)

(* The one confident typo correction among [candidates], or [None]:
   a unique nearest name within two edits, and never a guess between
   two equally near names. *)
let typo_candidate name candidates =
  if String.length name < 3 then None
  else
    let scored =
      candidates
      |> List.sort_uniq String.compare
      |> List.filter (fun candidate -> candidate <> name)
      |> List.map (fun candidate -> (distance name candidate, candidate))
      |> List.filter (fun (d, _) -> d <= 2)
      |> List.sort (fun (a, _) (b, _) -> compare a b)
    in
    match scored with
    | [ (_, candidate) ] -> Some candidate
    | (d, candidate) :: (d2, _) :: _ when d < d2 -> Some candidate
    | _ -> None

(* Context shared by the quick-fix and switch-arm modules. *)
type context = {
  cache : Driver_lsp_diag.cache;
  roots : string list;
  documents : (string * string) list;
  uri : string;
  target : Target.t;
  text : string;
  file : A.file;
}

let action ctx title diagnostic edits =
  action_json ~uri:ctx.uri ~text:ctx.text ~title ~kind:"quickfix" ~diagnostic
    ~preferred:true edits

let backtick_name message =
  match String.index_opt message '`' with
  | None -> None
  | Some first -> (
      match String.index_from_opt message (first + 1) '`' with
      | Some last -> Some (String.sub message (first + 1) (last - first - 1))
      | None -> None)

let starts_with prefix text = String.starts_with ~prefix text

(* Every expression in the file, for finding the node a diagnostic
   span names. *)
let all_exprs file =
  let acc = ref [] in
  let rec expr (e : A.expr) =
    acc := e :: !acc;
    match e.edesc with
    | A.Expr_literal _ | A.Expr_null | A.Expr_name _ | A.Expr_dot_shorthand _
    | A.Expr_type _ | A.Expr_unreachable | A.Expr_invalid ->
        ()
    | A.Expr_unary (_, inner)
    | A.Expr_propagate inner
    | A.Expr_unwrap_optional inner ->
        expr inner
    | A.Expr_binary (_, a, b) ->
        expr a;
        expr b
    | A.Expr_range (a, b, _) ->
        Option.iter expr a;
        Option.iter expr b
    | A.Expr_call (callee, args) ->
        expr callee;
        List.iter (fun (arg : A.arg) -> expr arg.arg_expr) args
    | A.Expr_field (inner, _) | A.Expr_tuple_index (inner, _) -> expr inner
    | A.Expr_index (a, b) ->
        expr a;
        expr b
    | A.Expr_slice (a, lo, hi, _) ->
        expr a;
        Option.iter expr lo;
        Option.iter expr hi
    | A.Expr_list elems | A.Expr_vec (_, elems) -> List.iter expr elems
    | A.Expr_record (_, fields) -> List.iter (fun (_, v) -> expr v) fields
    | A.Expr_block block | A.Expr_unsafe block | A.Expr_comptime block ->
        block_ block
    | A.Expr_if if_ -> (
        expr if_.if_cond;
        block_ if_.if_then;
        match if_.if_else with
        | None -> ()
        | Some (A.Else_block block) -> block_ block
        | Some (A.Else_if inner) -> expr inner)
    | A.Expr_switch (scrutinee, arms) ->
        expr scrutinee;
        List.iter
          (fun (arm : A.arm) ->
            Option.iter expr arm.arm_guard;
            block_ arm.arm_body)
          arms
    | A.Expr_while (_, cond, _, body) ->
        expr cond;
        block_ body
    | A.Expr_closure (_, body) -> block_ body
    | A.Expr_intrinsic (_, args) -> List.iter expr args
    | A.Expr_asm (_, operands) -> List.iter (fun (v, _) -> expr v) operands
  and block_ (block : A.block) = List.iter stmt block.bstmts
  and stmt (stmt : A.stmt) =
    match stmt.sdesc with
    | A.Stmt_decl item -> item_ item
    | A.Stmt_expr e | A.Stmt_defer e | A.Stmt_errdefer e -> expr e
    | A.Stmt_assign (_, _, value) -> expr value
    | A.Stmt_return e | A.Stmt_break (_, e) -> Option.iter expr e
    | A.Stmt_continue _ | A.Stmt_invalid -> ()
    | A.Stmt_for (_, _, iterable, body) ->
        expr iterable;
        block_ body
  and item_ (item : A.item) =
    match item.idesc with
    | A.Item_fn fn -> Option.iter block_ fn.fbody
    | A.Item_binding binding -> Option.iter expr binding.binit
    | A.Item_test test -> block_ test.test_body
    | A.Item_comptime (_, e) -> expr e
    | A.Item_struct _ | A.Item_enum _ | A.Item_type_alias _ | A.Item_invalid ->
        ()
  in
  List.iter item_ file.A.fitems;
  !acc

let expr_at_span ctx (d : Diagnostic.t) =
  List.find_opt
    (fun (e : A.expr) ->
      e.espan.Span.start_off = d.span.Span.start_off
      && e.espan.Span.end_off = d.span.Span.end_off)
    (all_exprs ctx.file)

let top_item_at_name ctx (d : Diagnostic.t) =
  List.find_opt
    (fun (item : A.item) ->
      let name_span =
        match item.idesc with
        | A.Item_fn fn -> Some fn.fname.nspan
        | A.Item_binding binding -> (
            match binding.bpattern.pat_desc with
            | A.Pat_name id -> Some id.nspan
            | _ -> None)
        | _ -> None
      in
      match name_span with
      | Some span ->
          span.Span.start_off = d.span.Span.start_off
          && span.Span.end_off = d.span.Span.end_off
      | None -> false)
    ctx.file.A.fitems

let delete_item ctx (item : A.item) =
  delete_lines_span ctx.text ~with_leading:true item.ispan.Span.start_off
    item.ispan.Span.end_off

let contains needle text =
  let rec go i =
    i + String.length needle <= String.length text
    && (String.sub text i (String.length needle) = needle || go (i + 1))
  in
  go 0
