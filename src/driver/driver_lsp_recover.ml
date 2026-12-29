open Va_base
module A = Va_syntax.Ast

(* See the .mli for the contract. Region choice is deliberately
   statement-grained: replacing a subexpression with [unreachable]
   would give it type [never], which silently coerces into whatever
   the surrounding code expects and can invent types downstream.
   Removing a whole statement or declaration instead makes its
   dependents fail honestly, and the next recovery round removes
   them too. The finer regions (arm, guard, annotated initializer,
   annotated function body) are the ones where the surrounding
   signature or pattern still determines every remaining type. *)

type region = { rspan : Span.t; rcore : string option }
(* [rcore] is the placeholder the region starts with, padded with
   spaces to the region length. [None] pads the whole region with
   spaces, which is only valid where a declaration or statement can
   simply be absent. *)

let regions_of target text =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let acc = ref [] in
  let add span core = acc := { rspan = span; rcore = core } :: !acc in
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
        (* A stubbed condition still determines the branch types when
           nothing is captured from it. With a capture the stub would
           not typecheck, so the enclosing statement is the region. *)
        (match if_.if_capture with
        | None -> add if_.if_cond.espan (Some "unreachable")
        | Some _ -> ());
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
            add arm.arm_span (Some "else => { unreachable }");
            Option.iter
              (fun guard -> add guard.A.espan (Some "true"))
              arm.arm_guard;
            add arm.arm_body.bspan (Some "{ unreachable }");
            Option.iter expr arm.arm_guard;
            block_ arm.arm_body)
          arms
    | A.Expr_while (_, cond, capture, body) ->
        (match capture with
        | None -> add cond.espan (Some "unreachable")
        | Some _ -> ());
        expr cond;
        block_ body
    | A.Expr_closure (sig_, body) ->
        (match sig_.ret with
        | Some _ -> add body.bspan (Some "{ unreachable }")
        | None -> ());
        block_ body
    | A.Expr_intrinsic (_, args) -> List.iter expr args
    | A.Expr_asm (_, operands) -> List.iter (fun (v, _) -> expr v) operands
  and block_ (block : A.block) = List.iter stmt block.bstmts
  and stmt (stmt : A.stmt) =
    add stmt.sspan (Some "unreachable");
    match stmt.sdesc with
    | A.Stmt_decl item -> item_ item
    | A.Stmt_expr e | A.Stmt_defer e | A.Stmt_errdefer e -> expr e
    | A.Stmt_assign (target, _, value) ->
        (match target with
        | A.Target_expr e -> expr e
        | A.Target_pattern _ -> ());
        expr value
    | A.Stmt_return e | A.Stmt_break (_, e) -> Option.iter expr e
    | A.Stmt_continue _ | A.Stmt_invalid -> ()
    | A.Stmt_for (_, _, iterable, body) ->
        expr iterable;
        block_ body
  and item_ (item : A.item) =
    add item.ispan None;
    match item.idesc with
    | A.Item_fn fn ->
        (match (fn.fsig.ret, fn.fbody) with
        | Some _, Some body -> add body.bspan (Some "{ unreachable }")
        | _ -> ());
        Option.iter block_ fn.fbody
    | A.Item_binding binding ->
        (match (binding.bty, binding.binit) with
        | Some _, Some init -> add init.espan (Some "unreachable")
        | _ -> ());
        Option.iter expr binding.binit
    | A.Item_test test ->
        add test.test_body.bspan (Some "{ unreachable }");
        block_ test.test_body
    | A.Item_comptime (_, e) -> expr e
    | A.Item_struct _ | A.Item_enum _ | A.Item_type_alias _ | A.Item_invalid ->
        ()
  in
  List.iter item_ file.fitems;
  !acc

let span_length span = span.Span.end_off - span.Span.start_off

let contains outer inner_start =
  outer.Span.start_off <= inner_start && inner_start < outer.Span.end_off

let within inner outer =
  outer.Span.start_off <= inner.Span.start_off
  && inner.Span.end_off <= outer.Span.end_off

let replacement_of region =
  let length = span_length region.rspan in
  match region.rcore with
  | None -> Some (String.make length ' ')
  | Some core ->
      if length >= String.length core then
        Some (core ^ String.make (length - String.length core) ' ')
      else if core = "unreachable" then
        (* A short statement can simply be absent; the enclosing
           block may then fail and escalate next round. *)
        Some (String.make length ' ')
      else None

let neutralize target ~text ~already diags =
  let regions = regions_of target text in
  let usable region =
    (not (List.exists (fun span -> span = region.rspan) already))
    && (not
          (List.exists
             (fun span -> within region.rspan span && region.rspan <> span)
             already))
    && replacement_of region <> None
  in
  let chosen =
    diags
    |> List.filter (fun (d : Diagnostic.t) -> d.severity = Diagnostic.Error)
    |> List.filter_map (fun (d : Diagnostic.t) ->
        if span_length d.span <= 0 then None
        else
          regions
          |> List.filter (fun region ->
              usable region && contains region.rspan d.span.Span.start_off)
          |> List.sort (fun a b ->
              compare (span_length a.rspan) (span_length b.rspan))
          |> function
          | region :: _ -> Some region
          | [] -> None)
    |> List.sort_uniq (fun a b ->
        compare
          (a.rspan.Span.start_off, a.rspan.Span.end_off)
          (b.rspan.Span.start_off, b.rspan.Span.end_off))
  in
  (* Overlapping choices conflict when applied; the larger region
     already covers the smaller one's error. *)
  chosen
  |> List.filter (fun region ->
      not
        (List.exists
           (fun other ->
             other.rspan <> region.rspan && within region.rspan other.rspan)
           chosen))
  |> List.filter_map (fun region ->
      Option.map (fun text -> (region.rspan, text)) (replacement_of region))

let apply text replacements =
  let buffer = Bytes.of_string text in
  List.iter
    (fun (span, replacement) ->
      Bytes.blit_string replacement 0 buffer span.Span.start_off
        (String.length replacement))
    replacements;
  Bytes.to_string buffer

(* Each round re-analyzes the neutralized text; dependencies come
   from the caller's fingerprint cache, so a round costs one
   root-module typecheck. The rounds are capped so a file with
   errors everywhere degrades to no recovered types rather than
   making hover and hints slow. *)
let max_rounds = 8

let recover target ~text ~analyze diags =
  let rec round current_text current_diags regions rounds_left =
    if rounds_left <= 0 then (None, regions)
    else
      match
        neutralize target ~text:current_text ~already:regions current_diags
      with
      | [] -> (None, regions)
      | replacements -> (
          let next_text = apply current_text replacements in
          let regions = regions @ List.map fst replacements in
          let next_diags, next_hir = analyze next_text in
          match next_hir with
          | Some _ -> (next_hir, regions)
          | None -> round next_text next_diags regions (rounds_left - 1))
  in
  round text diags [] max_rounds

let key ~uri ~text ~buffers ~deps =
  Digest.to_hex
    (Digest.string
       (uri ^ "\x00" ^ text ^ "\x00"
       ^ String.concat "\x00"
           (List.map
              (fun (path, text) -> path ^ "\x00" ^ text)
              (List.sort compare buffers))
       ^ "\x00"
       ^ String.concat "\x00"
           (List.map (fun (path, text) -> path ^ "\x00" ^ text) deps)))

let cached ~table target ~documents ~uri ~dep_paths ~text ~analyze diags =
  if
    String.length text > 1_000_000
    || not
         (List.exists
            (fun (d : Diagnostic.t) -> d.severity = Diagnostic.Error)
            diags)
  then (None, [])
  else
    let buffers =
      List.map
        (fun (doc_uri, doc_text) ->
          ( Driver_lsp_pos.normalize_path (Driver_lsp_decls.path_of_uri doc_uri),
            doc_text ))
        documents
    in
    let dep_text path =
      match List.assoc_opt path buffers with
      | Some text -> text
      | None -> (
          try In_channel.with_open_bin path In_channel.input_all
          with Sys_error _ -> "")
    in
    let key =
      key ~uri ~text ~buffers
        ~deps:(List.map (fun path -> (path, dep_text path)) dep_paths)
    in
    match Hashtbl.find_opt table key with
    | Some result -> result
    | None ->
        let result = recover target ~text ~analyze diags in
        if Hashtbl.length table > 128 then Hashtbl.clear table;
        Hashtbl.replace table key result;
        result
