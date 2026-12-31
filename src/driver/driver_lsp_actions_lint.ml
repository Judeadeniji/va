open Va_base
module A = Va_syntax.Ast
open Driver_lsp_action_edit

(* Quick fixes for the control-flow lints whose span is dead weight:
   self-assignment, dead stores of a literal or plain read, and
   switch arms an earlier arm already covers. Wired into the
   registry in Driver_lsp_actions_quick by diagnostic code. *)

(* Every statement in the file, for fixes that delete or rewrite the
   statement a diagnostic spans. *)
let all_stmts (file : A.file) =
  let found = ref [] in
  let rec block_ (block : A.block) = List.iter stmt_ block.bstmts
  and stmt_ (stmt : A.stmt) =
    found := stmt :: !found;
    match stmt.sdesc with
    | A.Stmt_decl item -> item_ item
    | A.Stmt_expr e | A.Stmt_defer e | A.Stmt_errdefer e -> expr e
    | A.Stmt_assign (_, _, value) -> expr value
    | A.Stmt_return e | A.Stmt_break (_, e) -> Option.iter expr e
    | A.Stmt_continue _ | A.Stmt_invalid -> ()
    | A.Stmt_for (_, _, iterable, body) ->
        expr iterable;
        block_ body
  and expr (e : A.expr) =
    match e.edesc with
    | A.Expr_block block | A.Expr_unsafe block | A.Expr_comptime block ->
        block_ block
    | A.Expr_if if_ -> (
        block_ if_.if_then;
        match if_.if_else with
        | Some (A.Else_block block) -> block_ block
        | Some (A.Else_if inner) -> expr inner
        | None -> ())
    | A.Expr_switch (_, arms) ->
        List.iter (fun (arm : A.arm) -> block_ arm.arm_body) arms
    | A.Expr_while (_, _, _, body) -> block_ body
    | A.Expr_closure (_, body) -> block_ body
    | _ -> ()
  and item_ (item : A.item) =
    match item.idesc with
    | A.Item_fn fn -> Option.iter block_ fn.fbody
    | A.Item_test test -> block_ test.test_body
    | _ -> ()
  in
  List.iter item_ file.A.fitems;
  !found

(* Deleting the whole lines a span owns, or nothing when it shares a
   line with code that stays. *)
let remove_span_fix ctx (d : Diagnostic.t) title start stop =
  match delete_lines_span ctx.text ~with_leading:false start stop with
  | Some (start, stop) -> [ action ctx title d [ replace start stop "" ] ]
  | None -> []

(* [x = x] does nothing; the diagnostic spans the statement. *)
let self_assignment_fix ctx (d : Diagnostic.t) =
  remove_span_fix ctx d "Remove self-assignment" d.span.Span.start_off
    d.span.Span.end_off

(* A dead store whose value is a literal or a plain read can go: the
   assignment form only, since removing a declaration would undeclare
   the name, and only when evaluating the value cannot panic or call
   anything. *)
let dead_store_fix ctx (d : Diagnostic.t) =
  let pure (e : A.expr) =
    match e.edesc with
    | A.Expr_literal _ | A.Expr_null | A.Expr_name _ | A.Expr_dot_shorthand _ ->
        true
    | A.Expr_field ({ A.edesc = A.Expr_name _; _ }, _) -> true
    | _ -> false
  in
  all_stmts ctx.file
  |> List.find_opt (fun (stmt : A.stmt) ->
      match stmt.sdesc with
      | A.Stmt_assign
          (A.Target_expr { A.edesc = A.Expr_name [ id ]; _ }, A.Assign, value)
        ->
          id.A.nspan.Span.start_off = d.span.Span.start_off && pure value
      | _ -> false)
  |> function
  | Some stmt ->
      remove_span_fix ctx d "Remove dead assignment" stmt.sspan.Span.start_off
        stmt.sspan.Span.end_off
  | None -> []

(* The diagnostic spans the whole arm; deleting its lines is safe
   because the arm can never match. *)
let unreachable_arm_fix ctx (d : Diagnostic.t) =
  remove_span_fix ctx d "Remove unreachable switch arm" d.span.Span.start_off
    d.span.Span.end_off

(* The diagnostic's own fix payload: the same edit [va lint --fix]
   applies, for families whose fix is a single span replacement. *)
let payload_fix ctx (d : Diagnostic.t) =
  match d.fix with
  | None -> []
  | Some fix -> (
      let replacement =
        match (fix.fix_text, fix.fix_from_span) with
        | Some text, _ -> Some text
        | None, Some span
          when span.Span.start_off >= 0
               && span.Span.end_off <= String.length ctx.text ->
            Some
              (String.sub ctx.text span.Span.start_off
                 (span.Span.end_off - span.Span.start_off))
        | None, _ -> None
      in
      match replacement with
      | Some text ->
          [
            action ctx fix.fix_title d
              [
                replace fix.fix_span.Span.start_off fix.fix_span.Span.end_off
                  text;
              ];
          ]
      | None -> [])

(* A repeated pure operand: delete it with the [&&] or [||] before
   it. Only when nothing but whitespace sits between the operator
   and the operand. *)
let duplicate_condition_fix ctx (d : Diagnostic.t) =
  let text = ctx.text in
  let start = d.span.Span.start_off in
  let rec skip_ws i =
    if i > 0 && (text.[i - 1] = ' ' || text.[i - 1] = '\t') then skip_ws (i - 1)
    else i
  in
  let op_end = skip_ws start in
  if
    op_end >= 2
    && ((text.[op_end - 2] = '&' && text.[op_end - 1] = '&')
       || (text.[op_end - 2] = '|' && text.[op_end - 1] = '|'))
  then
    [
      action ctx "Remove duplicate condition" d
        [ replace (op_end - 2) d.span.Span.end_off "" ];
    ]
  else []

(* Every [if] expression in the file, for the redundant-else fix. *)
let all_ifs (file : A.file) =
  let found = ref [] in
  let rec block_ (block : A.block) = List.iter stmt_ block.bstmts
  and stmt_ (stmt : A.stmt) =
    match stmt.sdesc with
    | A.Stmt_decl item -> item_ item
    | A.Stmt_expr e | A.Stmt_defer e | A.Stmt_errdefer e -> expr e
    | A.Stmt_assign (_, _, value) -> expr value
    | A.Stmt_return e | A.Stmt_break (_, e) -> Option.iter expr e
    | A.Stmt_continue _ | A.Stmt_invalid -> ()
    | A.Stmt_for (_, _, iterable, body) ->
        expr iterable;
        block_ body
  and expr (e : A.expr) =
    match e.edesc with
    | A.Expr_if if_ -> (
        found := if_ :: !found;
        expr if_.if_cond;
        block_ if_.if_then;
        match if_.if_else with
        | Some (A.Else_block block) -> block_ block
        | Some (A.Else_if inner) -> expr inner
        | None -> ())
    | A.Expr_block block | A.Expr_unsafe block | A.Expr_comptime block ->
        block_ block
    | A.Expr_switch (scrut, arms) ->
        expr scrut;
        List.iter (fun (arm : A.arm) -> block_ arm.arm_body) arms
    | A.Expr_while (_, cond, _, body) ->
        expr cond;
        block_ body
    | A.Expr_closure (_, body) -> block_ body
    | A.Expr_binary (_, a, b) ->
        expr a;
        expr b
    | A.Expr_unary (_, a) | A.Expr_propagate a | A.Expr_unwrap_optional a ->
        expr a
    | A.Expr_call (callee, args) ->
        expr callee;
        List.iter (fun (a : A.arg) -> expr a.arg_expr) args
    | _ -> ()
  and item_ (item : A.item) =
    match item.idesc with
    | A.Item_fn fn -> Option.iter block_ fn.fbody
    | A.Item_test test -> block_ test.test_body
    | A.Item_binding b -> Option.iter expr b.binit
    | _ -> ()
  in
  List.iter item_ file.A.fitems;
  !found

(* The branch above always leaves, so the [else] block's statements
   can move after the [if]: replace everything from the end of the
   then block to the end of the else block with the else block's
   inner text, dedented to the closing brace's level. *)
let redundant_else_fix ctx (d : Diagnostic.t) =
  let text = ctx.text in
  all_ifs ctx.file
  |> List.find_opt (fun (if_ : A.if_expr) ->
      match if_.if_else with
      | Some (A.Else_block block) ->
          block.bspan.Span.start_off = d.span.Span.start_off
          && block.bspan.Span.end_off = d.span.Span.end_off
      | _ -> false)
  |> function
  | None -> []
  | Some if_ -> (
      match if_.if_else with
      | Some (A.Else_block block)
        when block.bspan.Span.end_off - block.bspan.Span.start_off >= 2 ->
          let inner_start = block.bspan.Span.start_off + 1 in
          let inner_end = block.bspan.Span.end_off - 1 in
          let inner = String.sub text inner_start (inner_end - inner_start) in
          if not (String.contains inner '\n') then []
          else
            let lines = String.split_on_char '\n' inner in
            let indent_of line =
              let rec count i =
                if i < String.length line && line.[i] = ' ' then count (i + 1)
                else i
              in
              count 0
            in
            let body_lines = List.filter (fun l -> String.trim l <> "") lines in
            let min_indent =
              List.fold_left
                (fun acc l -> min acc (indent_of l))
                max_int body_lines
            in
            (* The closing brace line sets the target level. *)
            let close_line_start =
              let rec back i =
                if i <= 0 || text.[i - 1] = '\n' then i else back (i - 1)
              in
              back (block.bspan.Span.end_off - 1)
            in
            let base =
              indent_of
                (String.sub text close_line_start
                   (block.bspan.Span.end_off - 1 - close_line_start))
            in
            let dedent = max 0 (min_indent - base) in
            let dedented =
              lines
              |> List.map (fun l ->
                  if String.length l >= dedent then
                    String.sub l dedent (String.length l - dedent)
                  else l)
              |> String.concat "\n"
            in
            [
              action ctx "Remove redundant `else`" d
                [
                  replace if_.if_then.bspan.Span.end_off
                    block.bspan.Span.end_off dedented;
                ];
            ]
      | _ -> [])

(* [pub] that nothing outside can use: delete the keyword (and a
   [(package)] after it) just before the declaration name the
   diagnostic spans, or at the span start for a test. *)
let redundant_pub_fix ctx (d : Diagnostic.t) =
  let text = ctx.text in
  let starts_pub i =
    i + 3 <= String.length text && String.sub text i 3 = "pub"
  in
  let pub_end i =
    let j = i + 3 in
    if j + 9 <= String.length text && String.sub text j 9 = "(package)" then
      j + 9
    else j
  in
  let rec skip_ws i =
    if i < String.length text && (text.[i] = ' ' || text.[i] = '\t') then
      skip_ws (i + 1)
    else i
  in
  if starts_pub d.span.Span.start_off then
    [
      action ctx "Remove redundant `pub`" d
        [
          replace d.span.Span.start_off
            (skip_ws (pub_end d.span.Span.start_off))
            "";
        ];
    ]
  else
    let rec search i =
      if i < 0 then None
      else if starts_pub i && skip_ws (pub_end i) <= d.span.Span.start_off then
        (* Only keywords and whitespace may sit between [pub] and the
           name: [pub fn], [pub const], [pub struct], and so on. *)
        let between =
          String.sub text (pub_end i) (d.span.Span.start_off - pub_end i)
        in
        if
          String.for_all
            (fun c -> (c >= 'a' && c <= 'z') || c = ' ' || c = '\t' || c = '_')
            between
        then Some i
        else search (i - 1)
      else search (i - 1)
    in
    match search (d.span.Span.start_off - 3) with
    | Some i when d.span.Span.start_off - i <= 32 ->
        [
          action ctx "Remove redundant `pub`" d
            [ replace i (skip_ws (pub_end i)) "" ];
        ]
    | _ -> []

(* An import inside a function: move its whole declaration line to
   the top of the file. Only the plain [const x = @import("y")]
   statement form, on its own line. *)
let inline_import_fix ctx (d : Diagnostic.t) =
  all_stmts ctx.file
  |> List.find_opt (fun (stmt : A.stmt) ->
      match stmt.sdesc with
      | A.Stmt_decl
          {
            A.idesc =
              A.Item_binding
                {
                  A.binit =
                    Some { A.edesc = A.Expr_intrinsic (id, _); espan; _ };
                  _;
                };
            _;
          }
        when id.name = "import" && espan.Span.start_off = d.span.Span.start_off
        ->
          true
      | _ -> false)
  |> function
  | None -> []
  | Some stmt -> (
      match
        delete_lines_span ctx.text ~with_leading:false stmt.sspan.Span.start_off
          stmt.sspan.Span.end_off
      with
      | None -> []
      | Some (start, stop) ->
          let decl =
            String.trim
              (String.sub ctx.text stmt.sspan.Span.start_off
                 (stmt.sspan.Span.end_off - stmt.sspan.Span.start_off))
          in
          [
            action ctx "Move import to the top of the file" d
              [ insert 0 (decl ^ "\n"); replace start stop "" ];
          ])
