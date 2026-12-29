open Va_base
module D = Format_doc

let ( ^^ ) = D.( ^^ )

module T = Format_trivia

let binop_bp = function
  | Ast.Or -> 20
  | Ast.And -> 30
  | Ast.Eq | Ast.Not_eq | Ast.Lt | Ast.Le | Ast.Gt | Ast.Ge | Ast.Is_type -> 40
  | Ast.Bit_or -> 50
  | Ast.Bit_xor -> 60
  | Ast.Bit_and -> 70
  | Ast.Shl | Ast.Shr -> 80
  | Ast.Add | Ast.Sub | Ast.Add_wrap | Ast.Sub_wrap | Ast.Add_sat | Ast.Sub_sat
    ->
      90
  | Ast.Mul | Ast.Div | Ast.Rem | Ast.Mul_wrap | Ast.Mul_sat -> 100

let binop_text = function
  | Ast.Add -> "+"
  | Ast.Sub -> "-"
  | Ast.Mul -> "*"
  | Ast.Div -> "/"
  | Ast.Rem -> "%"
  | Ast.Add_wrap -> "+%"
  | Ast.Sub_wrap -> "-%"
  | Ast.Mul_wrap -> "*%"
  | Ast.Add_sat -> "+|"
  | Ast.Sub_sat -> "-|"
  | Ast.Mul_sat -> "*|"
  | Ast.Shl -> "<<"
  | Ast.Shr -> ">>"
  | Ast.Bit_and -> "&"
  | Ast.Bit_xor -> "^"
  | Ast.Bit_or -> "|"
  | Ast.Eq -> "=="
  | Ast.Not_eq -> "!="
  | Ast.Lt -> "<"
  | Ast.Le -> "<="
  | Ast.Gt -> ">"
  | Ast.Ge -> ">="
  | Ast.And -> "&&"
  | Ast.Is_type -> "is"
  | Ast.Or -> "||"

let nonassoc = function
  | Ast.Eq | Ast.Not_eq | Ast.Lt | Ast.Le | Ast.Gt | Ast.Ge | Ast.Is_type ->
      true
  | Ast.Add | Ast.Sub | Ast.Mul | Ast.Div | Ast.Rem | Ast.Add_wrap
  | Ast.Sub_wrap | Ast.Mul_wrap | Ast.Add_sat | Ast.Sub_sat | Ast.Mul_sat
  | Ast.Shl | Ast.Shr | Ast.Bit_and | Ast.Bit_xor | Ast.Bit_or | Ast.And
  | Ast.Or ->
      false

let expr_bp (e : Ast.expr) =
  match e.Ast.edesc with
  | Ast.Expr_binary (op, _, _) -> binop_bp op
  | Ast.Expr_range _ -> 10
  | Ast.Expr_unary _ -> 110
  | Ast.Expr_block _ | Ast.Expr_if _ | Ast.Expr_switch _ | Ast.Expr_while _
  | Ast.Expr_closure _ | Ast.Expr_unsafe _ | Ast.Expr_comptime _ ->
      0
  | Ast.Expr_literal _ | Ast.Expr_null | Ast.Expr_name _
  | Ast.Expr_dot_shorthand _ | Ast.Expr_call _ | Ast.Expr_field _
  | Ast.Expr_tuple_index _ | Ast.Expr_index _ | Ast.Expr_slice _
  | Ast.Expr_propagate _ | Ast.Expr_unwrap_optional _ | Ast.Expr_list _
  | Ast.Expr_vec _ | Ast.Expr_record _ | Ast.Expr_intrinsic _ | Ast.Expr_type _
  | Ast.Expr_asm _ | Ast.Expr_unreachable | Ast.Expr_invalid ->
      120

(* Header contexts: block-call sugar off for the whole subtree,
   applied when the document is forced in sequence. *)
let rec header_expr p st e =
  D.defer (fun () -> T.with_no_block st (fun () -> expr p st ~ctx:0 e))

and expr p st ~ctx (e : Ast.expr) =
  let leading = T.inline_before st e.Ast.espan.Span.start_off in
  let doc = expr_desc p st ~ctx e in
  if expr_bp e < ctx then leading ^^ D.text "(" ^^ doc ^^ D.text ")"
  else leading ^^ doc

and expr_desc p st ~ctx (e : Ast.expr) =
  match e.Ast.edesc with
  | Ast.Expr_literal lit -> Format_type.literal lit
  | Ast.Expr_null -> D.text "null"
  | Ast.Expr_name idents -> Format_type.path idents
  | Ast.Expr_dot_shorthand id ->
      D.text "."
      ^^ T.inline_before st id.Ast.nspan.Span.start_off
      ^^ D.text id.Ast.name
  | Ast.Expr_unreachable -> D.text "unreachable"
  | Ast.Expr_unary (op, operand) ->
      let op_text, space =
        match (op, operand.Ast.edesc) with
        | Ast.Neg, Ast.Expr_unary (Ast.Neg, _) -> ("-", " ")
        | Ast.Addr, Ast.Expr_unary (Ast.Addr, _) -> ("&", " ")
        | Ast.Neg, _ -> ("-", "")
        | Ast.Not, _ -> ("!", "")
        | Ast.Bit_not, _ -> ("~", "")
        | Ast.Addr, _ -> ("&", "")
        | Ast.Deref, _ -> ("*", "")
      in
      D.text op_text ^^ D.text space ^^ expr p st ~ctx:110 operand
  | Ast.Expr_binary (op, lhs, rhs) ->
      let bp = binop_bp op in
      let lhs_ctx = if nonassoc op then bp + 1 else bp in
      D.group
        (expr p st ~ctx:lhs_ctx lhs
        ^^ D.text (" " ^ binop_text op)
        ^^ D.indent (D.line ^^ expr p st ~ctx:(bp + 1) rhs))
  | Ast.Expr_range (lo, hi, inclusive) ->
      let lo_doc =
        match lo with Some lo -> expr p st ~ctx:11 lo | None -> D.empty
      in
      let hi_doc =
        match hi with Some hi -> expr p st ~ctx:11 hi | None -> D.empty
      in
      D.group
        (lo_doc
        ^^ D.text (if inclusive then "..=" else "..")
        ^^ D.indent (D.softline ^^ hi_doc))
  | Ast.Expr_call (callee, args) -> call p st callee args
  | Ast.Expr_field (base, field) ->
      expr p st ~ctx:120 base ^^ D.text "."
      ^^ T.inline_before st field.Ast.nspan.Span.start_off
      ^^ D.text field.Ast.name
  | Ast.Expr_tuple_index (base, index) ->
      expr p st ~ctx:120 base ^^ D.text "." ^^ D.text index
  | Ast.Expr_index (base, index) ->
      expr p st ~ctx:120 base ^^ D.text "[" ^^ expr p st ~ctx:0 index
      ^^ D.text "]"
  | Ast.Expr_slice (base, lo, hi, inclusive) ->
      let opt = function Some e -> expr p st ~ctx:11 e | None -> D.empty in
      expr p st ~ctx:120 base ^^ D.text "[" ^^ opt lo
      ^^ D.text (if inclusive then "..=" else "..")
      ^^ opt hi ^^ D.text "]"
  | Ast.Expr_propagate base -> expr p st ~ctx:120 base ^^ D.text "?"
  | Ast.Expr_unwrap_optional base -> expr p st ~ctx:120 base ^^ D.text ".?"
  | Ast.Expr_list elems ->
      T.comma_list st ~open_:"[" ~close:"]" ~pad:false
        ~after_off:e.Ast.espan.Span.start_off ~close_char:']'
        (List.map
           (fun elem ->
             {
               T.start = elem.Ast.espan.Span.start_off;
               end_ = elem.Ast.espan.Span.end_off;
               build = (fun () -> expr p st ~ctx:0 elem);
             })
           elems)
  | Ast.Expr_vec (elem_ty, lanes) ->
      D.text "vec("
      ^^ p.T.ty st ~ctx:T.Ty_top elem_ty
      ^^ D.text (", " ^ string_of_int (List.length lanes) ^ ") ")
      ^^ T.comma_list st ~open_:"{" ~close:"}" ~pad:true ~first_inline:true
           ~after_off:e.Ast.espan.Span.start_off ~close_char:'}'
           (List.map
              (fun lane ->
                {
                  T.start = lane.Ast.espan.Span.start_off;
                  end_ = lane.Ast.espan.Span.end_off;
                  build = (fun () -> expr p st ~ctx:0 lane);
                })
              lanes)
  | Ast.Expr_record (path, []) -> (
      match path with
      | Some idents -> Format_type.path idents ^^ D.text " {}"
      | None -> D.text "{}")
  | Ast.Expr_record (path, fields) ->
      let head =
        match path with
        | Some idents -> Format_type.path idents ^^ D.text " "
        | None -> D.empty
      in
      head
      ^^ T.comma_list st ~open_:"{" ~close:"}" ~pad:true ~first_inline:true
           ~after_off:e.Ast.espan.Span.start_off ~close_char:'}'
           (List.map
              (fun (name, value) ->
                {
                  T.start = name.Ast.nspan.Span.start_off;
                  end_ = value.Ast.espan.Span.end_off;
                  build =
                    (fun () ->
                      let shorthand =
                        match value.Ast.edesc with
                        | Ast.Expr_name [ id ] ->
                            id.Ast.name = name.Ast.name
                            && id.Ast.nspan = name.Ast.nspan
                        | _ -> false
                      in
                      T.inline_before st name.Ast.nspan.Span.start_off
                      ^^ D.text name.Ast.name
                      ^^
                      if shorthand then D.empty
                      else D.text ": " ^^ expr p st ~ctx:0 value);
                })
              fields)
  | Ast.Expr_block b -> block p st ~force:false b
  | Ast.Expr_if if_ -> if_expr p st if_
  | Ast.Expr_switch (scrutinee, arms) ->
      let head = D.text "switch " ^^ header_expr p st scrutinee in
      if arms = [] && not (T.has_comment_before st e.Ast.espan.Span.end_off)
      then head ^^ D.text " {}"
      else
        head ^^ D.text " {"
        ^^ D.indent
             (D.hardline
             ^^ T.seq st ~close_off:e.Ast.espan.Span.end_off
                  (List.map (arm_elem p st) arms))
        ^^ D.hardline ^^ D.text "}"
  | Ast.Expr_while (label, cond, capture, body) ->
      let label_doc =
        match label with
        | Some id -> D.text (":" ^ id.Ast.name ^ " ")
        | None -> D.empty
      in
      label_doc ^^ D.text "while "
      ^^ cond_capture p st cond capture
      ^^ D.text " "
      ^^ block p st ~force:false body
  | Ast.Expr_closure (sig_, body) ->
      Format_type.fn_type p st ~after_off:e.Ast.espan.Span.start_off sig_
      ^^ D.text " "
      ^^ block p st ~force:false body
  | Ast.Expr_intrinsic (name, args) ->
      let head = D.text ("@" ^ name.Ast.name) in
      if args = [] && e.Ast.espan.Span.end_off = name.Ast.nspan.Span.end_off
      then head
      else
        head
        ^^ T.comma_list st ~open_:"(" ~close:")" ~pad:false
             ~after_off:name.Ast.nspan.Span.end_off ~close_char:')'
             (List.map
                (fun arg ->
                  {
                    T.start = arg.Ast.espan.Span.start_off;
                    end_ = arg.Ast.espan.Span.end_off;
                    build = (fun () -> expr p st ~ctx:0 arg);
                  })
                args)
  | Ast.Expr_type t ->
      (match t.Ast.tdesc with
      | (Ast.Ty_union _ | Ast.Ty_fn _) when ctx > 0 -> raise T.Unrepresentable
      | Ast.Ty_name _ | Ast.Ty_error | Ast.Ty_optional _ | Ast.Ty_pointer _
      | Ast.Ty_many_pointer _ | Ast.Ty_sentinel_pointer _ | Ast.Ty_slice _
      | Ast.Ty_array _ | Ast.Ty_tuple _ | Ast.Ty_record _ | Ast.Ty_literal _
      | Ast.Ty_null | Ast.Ty_applied _ | Ast.Ty_invalid | Ast.Ty_union _
      | Ast.Ty_fn _ ->
          ());
      (* A type expression written [struct { ... }] (a type function
         returning an anonymous struct) parses to the same record type as
         a bare [{ ... }] in type position, so the keyword survives only
         in the source: the expression span starts at [struct], before
         the type span. Dropping it would print a block or record
         literal, corrupting the program. *)
      let struct_prefix =
        if
          e.Ast.espan.Span.start_off < t.Ast.tspan.Span.start_off
          && T.starts_with_at st e.Ast.espan.Span.start_off "struct"
        then D.text "struct "
        else D.empty
      in
      struct_prefix ^^ p.T.ty st ~ctx:T.Ty_top t
  | Ast.Expr_unsafe b -> D.text "unsafe " ^^ block p st ~force:false b
  | Ast.Expr_comptime b -> D.text "comptime " ^^ block p st ~force:false b
  | Ast.Expr_asm (template, operands) ->
      let operand_docs =
        List.map
          (fun (operand, role) ->
            D.text "," ^^ D.line ^^ expr p st ~ctx:0 operand ^^ D.text " : "
            ^^ T.inline_before st role.Ast.nspan.Span.start_off
            ^^ D.text role.Ast.name)
          operands
      in
      D.group
        (D.text "asm("
        ^^ D.indent
             (D.softline
             ^^ Format_type.literal template
             ^^ D.concat operand_docs)
        ^^ D.softline ^^ D.text ")")
  | Ast.Expr_invalid -> raise T.Unrepresentable

and call p st (callee : Ast.expr) args =
  D.defer (fun () -> call_now p st callee args)

and call_now p st (callee : Ast.expr) args =
  let sugar =
    if T.no_block st then None
    else
      match (callee.Ast.edesc, args) with
      | (Ast.Expr_name _ | Ast.Expr_field _), [ arg ]
        when arg.Ast.arg_name = None && not arg.Ast.arg_spread -> (
          match arg.Ast.arg_expr.Ast.edesc with
          | Ast.Expr_block b -> Some b
          | _ -> None)
      | _ -> None
  in
  match sugar with
  | Some b ->
      expr p st ~ctx:120 callee ^^ D.text " " ^^ block p st ~force:false b
  | None ->
      expr p st ~ctx:120 callee
      ^^ T.comma_list st ~open_:"(" ~close:")" ~pad:false
           ~after_off:callee.Ast.espan.Span.end_off ~close_char:')'
           (List.map
              (fun arg ->
                {
                  T.start = arg.Ast.arg_span.Span.start_off;
                  end_ = arg.Ast.arg_span.Span.end_off;
                  build =
                    (fun () ->
                      (if arg.Ast.arg_spread then D.text "..." else D.empty)
                      ^^ (match arg.Ast.arg_name with
                        | Some name ->
                            T.inline_before st name.Ast.nspan.Span.start_off
                            ^^ D.text name.Ast.name ^^ D.text ": "
                        | None -> D.empty)
                      ^^ expr p st ~ctx:0 arg.Ast.arg_expr);
                })
              args)

and cond_capture p st cond capture =
  match capture with
  | Some id ->
      D.text "(" ^^ header_expr p st cond ^^ D.text ")"
      ^^ T.inline_before st id.Ast.nspan.Span.start_off
      ^^ D.text (" |" ^ id.Ast.name ^ "|")
  | None -> header_expr p st cond

and if_expr p st (if_ : Ast.if_expr) =
  let head =
    (if if_.Ast.if_comptime then D.text "comptime " else D.empty)
    ^^ D.text "if "
    ^^ cond_capture p st if_.Ast.if_cond if_.Ast.if_capture
    ^^ D.text " "
    ^^ block p st ~force:false if_.Ast.if_then
  in
  match if_.Ast.if_else with
  | None -> head
  | Some (Ast.Else_block b) ->
      head ^^ D.text " else " ^^ block p st ~force:false b
  | Some (Ast.Else_if e) -> head ^^ D.text " else " ^^ expr p st ~ctx:0 e

and arm_elem p st (arm : Ast.arm) =
  {
    T.start = arm.Ast.arm_span.Span.start_off;
    end_ = arm.Ast.arm_span.Span.end_off;
    build = (fun () -> arm_doc p st arm);
  }

and arm_doc p st (arm : Ast.arm) =
  let head =
    match arm.Ast.arm_pat with
    | None ->
        if arm.Ast.arm_payload <> [] || Option.is_some arm.Ast.arm_guard then
          raise T.Unrepresentable
        else D.text "else"
    | Some pat -> (
        D.text "case "
        ^^ Format_type.pattern p st pat
        ^^ (match arm.Ast.arm_guard with
          | Some guard -> D.text " if " ^^ header_expr p st guard
          | None -> D.empty)
        ^^
        match arm.Ast.arm_payload with
        | [] -> D.empty
        | payload ->
            D.text " => |"
            ^^ D.concat
                 (List.mapi
                    (fun i id ->
                      (if i = 0 then D.empty else D.text ", ")
                      ^^ T.inline_before st id.Ast.nspan.Span.start_off
                      ^^ D.text id.Ast.name)
                    payload)
            ^^ D.text "|")
  in
  head ^^ D.text " " ^^ block p st ~force:false arm.Ast.arm_body

and block p st ~force (b : Ast.block) =
  D.defer (fun () -> block_now p st ~force b)

and block_now p st ~force (b : Ast.block) =
  let leading = D.force (T.inline_before st b.Ast.bspan.Span.start_off) in
  let has_inner_comments = T.has_comment_before st b.Ast.bspan.Span.end_off in
  match b.Ast.bstmts with
  | [] when not has_inner_comments -> leading ^^ D.text "{}"
  | [ single ]
    when (not force) && (not has_inner_comments) && single.Ast.sdocs = []
         && inlineable single ->
      leading
      ^^ D.group
           (D.text "{"
           ^^ D.indent (D.line ^^ stmt p st single)
           ^^ D.line ^^ D.text "}")
  | stmts ->
      leading ^^ D.text "{"
      ^^ D.indent
           (D.hardline
           ^^ T.seq st ~close_off:b.Ast.bspan.Span.end_off
                (List.map (stmt_elem p st) stmts))
      ^^ D.hardline ^^ D.text "}"

and inlineable (stmt : Ast.stmt) =
  match stmt.Ast.sdesc with
  | Ast.Stmt_decl item -> (
      match item.Ast.idesc with
      | Ast.Item_binding _ -> true
      | Ast.Item_fn _ | Ast.Item_struct _ | Ast.Item_enum _
      | Ast.Item_type_alias _ | Ast.Item_test _ | Ast.Item_comptime _
      | Ast.Item_invalid ->
          false)
  | Ast.Stmt_for _ | Ast.Stmt_invalid -> false
  | Ast.Stmt_expr e -> (
      match e.Ast.edesc with
      | Ast.Expr_block _ | Ast.Expr_if _ | Ast.Expr_switch _ | Ast.Expr_while _
      | Ast.Expr_closure _ | Ast.Expr_unsafe _ | Ast.Expr_comptime _ ->
          false
      | Ast.Expr_literal _ | Ast.Expr_null | Ast.Expr_name _
      | Ast.Expr_dot_shorthand _ | Ast.Expr_unary _ | Ast.Expr_binary _
      | Ast.Expr_range _ | Ast.Expr_call _ | Ast.Expr_field _
      | Ast.Expr_tuple_index _ | Ast.Expr_index _ | Ast.Expr_slice _
      | Ast.Expr_propagate _ | Ast.Expr_unwrap_optional _ | Ast.Expr_list _
      | Ast.Expr_vec _ | Ast.Expr_record _ | Ast.Expr_intrinsic _
      | Ast.Expr_type _ | Ast.Expr_asm _ | Ast.Expr_unreachable
      | Ast.Expr_invalid ->
          true)
  | Ast.Stmt_assign _ | Ast.Stmt_return _ | Ast.Stmt_break _
  | Ast.Stmt_continue _ | Ast.Stmt_defer _ | Ast.Stmt_errdefer _ ->
      true

and stmt p st (stmt : Ast.stmt) =
  match stmt.Ast.sdesc with
  | Ast.Stmt_decl item -> p.T.item st item
  | Ast.Stmt_expr e ->
      let leading = T.leading_before st stmt.Ast.sspan.Span.start_off in
      let doc =
        match e.Ast.edesc with
        | Ast.Expr_closure _ -> D.text "(" ^^ expr p st ~ctx:0 e ^^ D.text ")"
        | _ -> expr p st ~ctx:0 e
      in
      leading ^^ doc
  | Ast.Stmt_assign (target, op, value) ->
      T.leading_before st stmt.Ast.sspan.Span.start_off
      ^^ assign_target p st target
      ^^ D.text (" " ^ assign_op_text op ^ " ")
      ^^ expr p st ~ctx:0 value
  | Ast.Stmt_return value ->
      T.leading_before st stmt.Ast.sspan.Span.start_off
      ^^ D.text "return" ^^ opt_expr p st value
  | Ast.Stmt_break (label, value) ->
      T.leading_before st stmt.Ast.sspan.Span.start_off
      ^^ D.text "break" ^^ label_suffix label ^^ opt_expr p st value
  | Ast.Stmt_continue label ->
      T.leading_before st stmt.Ast.sspan.Span.start_off
      ^^ D.text "continue" ^^ label_suffix label
  | Ast.Stmt_defer e ->
      T.leading_before st stmt.Ast.sspan.Span.start_off
      ^^ D.text "defer " ^^ expr p st ~ctx:0 e
  | Ast.Stmt_errdefer e ->
      T.leading_before st stmt.Ast.sspan.Span.start_off
      ^^ D.text "errdefer " ^^ expr p st ~ctx:0 e
  | Ast.Stmt_for (label, pat, iterable, body) ->
      let label_doc =
        match label with
        | Some id -> D.text (":" ^ id.Ast.name ^ " ")
        | None -> D.empty
      in
      T.leading_before st stmt.Ast.sspan.Span.start_off
      ^^ label_doc ^^ D.text "for "
      ^^ Format_type.pattern p st pat
      ^^ D.text " in " ^^ header_expr p st iterable ^^ D.text " "
      ^^ block p st ~force:false body
  | Ast.Stmt_invalid -> raise T.Unrepresentable

and opt_expr p st = function
  | Some e -> D.text " " ^^ expr p st ~ctx:0 e
  | None -> D.empty

and label_suffix = function
  | Some id -> D.text (" :" ^ id.Ast.name)
  | None -> D.empty

and assign_target p st = function
  | Ast.Target_expr e -> expr p st ~ctx:0 e
  | Ast.Target_pattern pat -> Format_type.pattern p st pat

and assign_op_text = function
  | Ast.Assign -> "="
  | Ast.Assign_add -> "+="
  | Ast.Assign_sub -> "-="
  | Ast.Assign_mul -> "*="
  | Ast.Assign_div -> "/="
  | Ast.Assign_rem -> "%="
  | Ast.Assign_bit_and -> "&="
  | Ast.Assign_bit_or -> "|="
  | Ast.Assign_bit_xor -> "^="
  | Ast.Assign_shl -> "<<="
  | Ast.Assign_shr -> ">>="
  | Ast.Assign_add_sat -> "+|="
  | Ast.Assign_sub_sat -> "-|="
  | Ast.Assign_mul_sat -> "*|="

and stmt_elem p st (statement : Ast.stmt) =
  let start =
    let label_start =
      match statement.Ast.sdesc with
      | Ast.Stmt_for (Some id, _, _, _) -> id.Ast.nspan.Span.start_off - 1
      | _ -> max_int
    in
    List.fold_left min statement.Ast.sspan.Span.start_off
      (label_start
      :: List.map (fun d -> d.Ast.dspan.Span.start_off) statement.Ast.sdocs)
  in
  {
    T.start;
    end_ = statement.Ast.sspan.Span.end_off;
    build = (fun () -> stmt p st statement);
  }
