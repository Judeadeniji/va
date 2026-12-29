open Va_base
module A = Va_syntax.Ast
open Driver_lsp_decls

(* Sites where a type annotation can be added, or a written one
   removed: bindings (a destructuring pattern takes one annotation
   for the whole pattern, since VA patterns do not annotate the
   names inside) and function or closure return types. The type is
   the typechecker's, from Driver_lsp_types. A site with no
   resolved type is left out rather than guessed. *)

type site = {
  aname : string;
  aname_span : Span.t;
  ainsert : int;
  aty : string;
  awritten : (int * int) option;
  akind : [ `Binding | `Return ];
}

let sites ~cache ~roots ~documents ~uri target text =
  let resolved =
    Driver_lsp_types.resolved_types ~cache ~roots ~documents ~uri target text
  in
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let acc = ref [] in
  let colon_before offset =
    let rec back i =
      if i > 0 && (text.[i - 1] = ' ' || text.[i - 1] = '\t') then back (i - 1)
      else i
    in
    let stop = back offset in
    if stop > 0 && text.[stop - 1] = ':' then Some (stop - 1) else None
  in
  let written_of (ty : A.ty) =
    match colon_before ty.tspan.Span.start_off with
    | Some colon -> Some (colon, ty.tspan.Span.end_off)
    | None -> None
  in
  let smallest entries name span =
    entries
    |> List.filter (fun (entry_name, entry_span, _) ->
        entry_name = name
        && entry_span.Span.start_off <= span.Span.start_off
        && span.Span.end_off <= entry_span.Span.end_off)
    |> List.sort (fun (_, a, _) (_, b, _) ->
        compare
          (a.Span.end_off - a.Span.start_off)
          (b.Span.end_off - b.Span.start_off))
    |> function
    | (_, _, rendered) :: _ -> Some rendered
    | [] -> None
  in
  let pattern_ty (pat : A.pattern) =
    match pat.pat_desc with
    | A.Pat_name id -> smallest resolved.rbindings id.name id.nspan
    | _ -> (
        resolved.rpatterns
        |> List.filter (fun (span, _) ->
            span.Span.start_off = pat.pat_span.Span.start_off
            && span.Span.end_off = pat.pat_span.Span.end_off)
        |> function
        | (_, rendered) :: _ -> Some rendered
        | [] -> None)
  in
  let add_binding (binding : A.binding) =
    if import_literal_of binding = None then
      match pattern_ty binding.bpattern with
      | None -> ()
      | Some rendered ->
          let name =
            match pattern_names binding.bpattern with
            | id :: _ -> id.name
            | [] ->
                Driver_lsp_action_edit.slice text
                  binding.bpattern.pat_span.Span.start_off
                  binding.bpattern.pat_span.Span.end_off
          in
          acc :=
            {
              aname = name;
              aname_span = binding.bpattern.pat_span;
              (* A tuple or record pattern span ends before its
                 closing bracket; the annotation goes after it. *)
              ainsert =
                (let stop = binding.bpattern.pat_span.Span.end_off in
                 match binding.bpattern.pat_desc with
                 | A.Pat_tuple _ | A.Pat_record _ ->
                     if
                       stop < String.length text
                       && (text.[stop] = ']' || text.[stop] = '}')
                     then stop + 1
                     else stop
                 | _ -> stop);
              aty = rendered;
              awritten = Option.bind binding.bty written_of;
              akind = `Binding;
            }
            :: !acc
  in
  let add_return name name_span (sig_ : A.fn_sig) (body : A.block) rendered =
    match rendered with
    | None -> ()
    | Some rendered ->
        let rec back i =
          if i > 0 && (text.[i - 1] = ' ' || text.[i - 1] = '\t') then
            back (i - 1)
          else i
        in
        acc :=
          {
            aname = name;
            aname_span = name_span;
            ainsert = back body.bspan.Span.start_off;
            aty = rendered;
            awritten = Option.bind sig_.ret written_of;
            akind = `Return;
          }
          :: !acc
  in
  let rec expr (e : A.expr) =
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
    | A.Expr_closure (sig_, body) ->
        add_return "closure" body.bspan sig_ body
          (List.assoc_opt body.bspan.Span.start_off resolved.rclosure_returns);
        block_ body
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
    | A.Item_fn fn ->
        (match fn.fbody with
        | Some body ->
            add_return fn.fname.name fn.fname.nspan fn.fsig body
              (smallest resolved.rfn_returns fn.fname.name fn.fname.nspan)
        | None -> ());
        Option.iter block_ fn.fbody
    | A.Item_binding binding ->
        add_binding binding;
        Option.iter expr binding.binit
    | A.Item_test test -> block_ test.test_body
    | A.Item_comptime (_, e) -> expr e
    | A.Item_struct _ | A.Item_enum _ | A.Item_type_alias _ | A.Item_invalid ->
        ()
  in
  List.iter item_ file.fitems;
  List.rev !acc
