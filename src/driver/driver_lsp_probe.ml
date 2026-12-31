open Va_base
module A = Va_syntax.Ast
module H = Va_hir.Hir
open Driver_lsp_decls

(* Typing a receiver expression through the typechecker when syntax
   cannot name its type. The incomplete member access is removed, or
   the statement is completed with a probe binding, and the receiver
   expression's HIR type in that analysis decides. *)

(* Every HIR expression's span and type, for finding the receiver
   expression in a probe analysis. *)
let hir_expr_tys ?item_name (hir : H.module_) =
  let acc = ref [] in
  let rec expr (e : H.expr) =
    acc := (e.H.espan, e.H.ety) :: !acc;
    match e.H.edesc with
    | H.Expr_literal _ | H.Expr_null | H.Expr_name _ | H.Expr_dot_shorthand _
    | H.Expr_type _ | H.Expr_unreachable | H.Expr_invalid ->
        ()
    | H.Expr_unary (_, inner)
    | H.Expr_propagate inner
    | H.Expr_unwrap_optional inner ->
        expr inner
    | H.Expr_binary (_, a, b) ->
        expr a;
        expr b
    | H.Expr_range (a, b, _) ->
        Option.iter expr a;
        Option.iter expr b
    | H.Expr_call (_, callee, args) ->
        expr callee;
        List.iter (fun (arg : H.arg) -> expr arg.H.aexpr) args
    | H.Expr_field (inner, _) | H.Expr_tuple_index (inner, _) -> expr inner
    | H.Expr_index (a, b) ->
        expr a;
        expr b
    | H.Expr_slice (a, lo, hi, _) ->
        expr a;
        Option.iter expr lo;
        Option.iter expr hi
    | H.Expr_list elems -> List.iter expr elems
    | H.Expr_record (_, fields) -> List.iter (fun (_, v) -> expr v) fields
    | H.Expr_block block | H.Expr_unsafe block | H.Expr_comptime block ->
        block_ block
    | H.Expr_if (cond, _, then_block, else_branch, _) -> (
        expr cond;
        block_ then_block;
        match else_branch with
        | None -> ()
        | Some (H.Else_block block) -> block_ block
        | Some (H.Else_if inner) -> expr inner)
    | H.Expr_switch (scrutinee, arms) ->
        expr scrutinee;
        List.iter
          (fun (arm : H.arm) ->
            Option.iter expr arm.H.aguard;
            block_ arm.H.abody)
          arms
    | H.Expr_while (_, cond, _, body) ->
        expr cond;
        block_ body
    | H.Expr_closure (_, _, _, body) -> block_ body
    | H.Expr_intrinsic (_, _, _, args) -> List.iter expr args
    | H.Expr_asm (_, operands) -> List.iter (fun (v, _) -> expr v) operands
  and block_ (block : H.block) = List.iter stmt block.H.bstmts
  and stmt (stmt : H.stmt) =
    match stmt.H.sdesc with
    | H.Stmt_decl item -> item_ item
    | H.Stmt_expr e | H.Stmt_defer e | H.Stmt_errdefer e -> expr e
    | H.Stmt_assign (target, _, value) ->
        (match target with
        | H.Target_expr e -> expr e
        | H.Target_pattern _ -> ());
        expr value
    | H.Stmt_return e | H.Stmt_break (_, e) -> Option.iter expr e
    | H.Stmt_continue _ | H.Stmt_invalid -> ()
    | H.Stmt_for (_, _, iterable, body) ->
        expr iterable;
        block_ body
  and item_ (item : H.item) =
    match item.H.idesc with
    | H.Item_fn { fbody; _ } -> Option.iter block_ fbody
    | H.Item_binding { binit; _ } -> Option.iter expr binit
    | H.Item_test { test_body; _ } -> block_ test_body
    | H.Item_struct _ | H.Item_enum _ | H.Item_type_alias _ | H.Item_pruned
    | H.Item_invalid ->
        ()
  in
  let items =
    match item_name with
    | None -> hir.H.mitems
    | Some name -> (
        (* Instantiated generic bodies and merged dependency
           declarations carry spans from their own files at the same
           offsets, so the walk stays inside the item the receiver
           was written in, matched by name. *)
        hir.H.mitems
        |> List.filter (fun (item : H.item) ->
            match item.H.idesc with
            | H.Item_fn { fname; _ } -> fname = name
            | H.Item_binding { bpattern; _ } -> (
                match bpattern.H.pdesc with
                | H.Pat_name bound -> bound = name
                | H.Pat_tuple _ | H.Pat_record _ | H.Pat_wildcard
                | H.Pat_literal _ | H.Pat_range _ | H.Pat_path _ | H.Pat_type _
                | H.Pat_invalid ->
                    false)
            | H.Item_test { test_name; _ } -> test_name = name
            | H.Item_struct _ | H.Item_enum _ | H.Item_type_alias _
            | H.Item_pruned | H.Item_invalid ->
                false)
        |> function
        | [] -> hir.H.mitems
        | items -> items)
  in
  List.iter item_ items;
  !acc

(* Closers for the brackets a truncated probe leaves open, innermost
   first, from the token stream so strings and comments cannot fake a
   bracket. *)
let closers_for target text =
  let stack = ref [] in
  Driver_lsp_scan.tokens target text
  |> List.iter (fun (tok : Va_syntax.Token.t) ->
      match tok.kind with
      | Va_syntax.Token.Punct Va_syntax.Token.LParen -> stack := ")" :: !stack
      | Va_syntax.Token.Punct Va_syntax.Token.LBracket -> stack := "]" :: !stack
      | Va_syntax.Token.Punct Va_syntax.Token.LBrace -> stack := "}" :: !stack
      | Va_syntax.Token.Punct
          ( Va_syntax.Token.RParen | Va_syntax.Token.RBracket
          | Va_syntax.Token.RBrace ) -> (
          match !stack with _ :: rest -> stack := rest | [] -> ())
      | _ -> ());
  String.concat "\n" !stack

(* Probe texts that make the receiver a complete expression the
   typechecker can type, in the order worth trying. Each carries the
   receiver's span in the probe text.

   1. The document with the dot and partial member removed. Works
      when the receiver alone fits the context, the common case while
      typing a new statement.
   2. The document truncated at the receiver, brackets closed. Works
      when later code is what breaks analysis.
   3. The receiver's line replaced by a probe binding, truncated.
      Works when the context expects a different type than the
      receiver has, as in [return point.] from an [i32] function:
      the binding accepts any type, so the receiver still types. *)
(* Other incomplete member accesses in the file ([const a = maybe.]
   on an earlier line) would discard the probe analysis too. A dot
   at the end of a line is never finished code, so probes drop it. *)
let strip_dangling_dots text =
  let n = String.length text in
  let buffer = Buffer.create n in
  for i = 0 to n - 1 do
    let dangling =
      text.[i] = '.'
      && (i = 0 || text.[i - 1] <> '.')
      &&
      let j = ref (i + 1) in
      while !j < n && (text.[!j] = ' ' || text.[!j] = '\t') do
        incr j
      done;
      !j >= n || text.[!j] = '\n'
    in
    if not dangling then Buffer.add_char buffer text.[i]
  done;
  Buffer.contents buffer

let probes target text ~receiver_start ~receiver_end ~partial_end =
  let n = String.length text in
  let receiver =
    String.sub text receiver_start (receiver_end - receiver_start)
  in
  let removed =
    strip_dangling_dots
      (String.sub text 0 receiver_end
      ^ String.sub text partial_end (n - partial_end))
  in
  let truncated = String.sub text 0 receiver_end in
  let line_start, _ = Driver_lsp_pos.line_bounds text receiver_start in
  let indent =
    let i = ref line_start in
    while !i < n && (text.[!i] = ' ' || text.[!i] = '\t') do
      incr i
    done;
    String.sub text line_start (!i - line_start)
  in
  let binding_prefix =
    strip_dangling_dots (String.sub text 0 line_start)
    ^ indent ^ "const __va_probe = "
  in
  let binding = binding_prefix ^ receiver in
  (* [unreachable] before the closing brace satisfies a return type
     the truncated body no longer returns, which would otherwise
     discard the whole HIR analysis. *)
  let terminate body =
    let closers =
      closers_for target body |> String.split_on_char '\n'
      |> List.filter (fun closer -> closer <> "")
    in
    match List.rev closers with
    | "}" :: inner_rev ->
        body ^ "\n"
        ^ String.concat "\n" (List.rev inner_rev)
        ^ "\n unreachable\n}"
    | _ -> body ^ "\n" ^ String.concat "\n" closers
  in
  [
    (removed, receiver_start, receiver_end);
    (terminate truncated, receiver_start, receiver_end);
    ( terminate binding,
      String.length binding_prefix,
      String.length binding_prefix + String.length receiver );
  ]

let probe_receiver_ty ~cache ~roots ~documents ~uri target text ~receiver_start
    ~receiver_end ~partial_end =
  let documents = List.remove_assoc uri documents in
  probes target text ~receiver_start ~receiver_end ~partial_end
  |> List.find_map (fun (probe, start, stop) ->
      let _, _, hir, regions =
        Driver_lsp_diag.analysis_of ~include_tests:true ~cache ~roots
          ~documents:((uri, probe) :: documents)
          ~uri target probe
      in
      (* A receiver inside a neutralized region has no proved type;
         a receiver elsewhere keeps the type partial analysis proved
         for it, so member completion survives errors in other
         declarations. *)
      let hir =
        if
          List.exists
            (fun region ->
              region.Span.start_off < stop && start < region.Span.end_off)
            regions
        then None
        else hir
      in
      match hir with
      | None -> None
      | Some hir ->
          (* The receiver expression is the largest expression inside
             its span: a call span may cover only the callee in HIR,
             and a parenthesized receiver's inner expression is the
             typed one. *)
          let item_name =
            let file, _ = Va_syntax.Parser.parse_file_recover target probe in
            file.A.fitems
            |> List.find_opt (fun (item : A.item) ->
                item.ispan.Span.start_off <= start
                && start <= item.ispan.end_off)
            |> fun found ->
            Option.bind found (fun (item : A.item) ->
                match item.idesc with
                | A.Item_fn f -> Some f.fname.name
                | A.Item_binding b -> (
                    match pattern_names b.bpattern with
                    | id :: _ -> Some id.name
                    | [] -> None)
                | A.Item_test t -> Some t.test_name.ltext
                | A.Item_struct _ | A.Item_enum _ | A.Item_type_alias _
                | A.Item_comptime _ | A.Item_invalid ->
                    None)
          in
          hir_expr_tys ?item_name hir
          |> List.filter (fun (span, ty) ->
              span.Span.start_off >= start
              && span.end_off <= stop && ty <> H.Ty_invalid)
          |> List.sort (fun (a, ty_a) (b, ty_b) ->
              (* Inlined and instantiated bodies remap their
                 expressions onto the call span, so an exact-span
                 literal can sit beside the receiver's own type.
                 A member-bearing type wins that tie. *)
              let score = function
                | H.Ty_named _ | H.Ty_record _ | H.Ty_str | H.Ty_slice _
                | H.Ty_array _ | H.Ty_vec _ | H.Ty_pointer _ | H.Ty_optional _
                | H.Ty_error_union _ | H.Ty_join_handle _ ->
                    1
                | _ -> 0
              in
              compare
                (b.Span.end_off - b.start_off, score ty_b)
                (a.end_off - a.start_off, score ty_a))
          |> List.find_map (fun (_, ty) ->
              match ty with
              | H.Ty_fn _ | H.Ty_module _ | H.Ty_type -> None
              | ty -> Some ty))
