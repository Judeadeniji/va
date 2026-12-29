open Va_base
module A = Va_syntax.Ast
open Driver_lsp_decls
open Driver_lsp_action_edit

(* Refactor actions, each probed against the compiler before it is
   offered: the edit is applied to a copy of the document and the
   copy is re-analyzed, and the action appears only when the copy
   has no errors the original did not already have, so a refactor in
   a healthy declaration still works while another declaration is
   broken. That probe is what makes removing a type
   annotation honest (an annotation can be the reason the inferred
   type is what it is, as in [const x: i64 = 1]) and what keeps
   extract and inline from changing types.

   Extract function is deliberately absent: a top-level function
   needs a parameter per free variable with a type the editor can
   prove, must not capture a mutated [var] by copy, and must not
   contain [return], [break], or [continue] aimed outside the
   selection. The editor cannot prove all of that today, so it
   offers extract variable instead and says so in the docs. *)

type context = {
  cache : Driver_lsp_diag.cache;
  roots : string list;
  documents : (string * string) list;
  uri : string;
  target : Target.t;
  text : string;
  file : A.file;
  original_errors : (string * string) list Lazy.t;
      (* (code, message) of every error in the unedited document,
         the baseline a probed edit must not add to. Spans are not
         compared: an edit shifts offsets after it. *)
}

let edited_documents ctx edited =
  (ctx.uri, edited) :: List.remove_assoc ctx.uri ctx.documents

let error_keys diags =
  List.filter_map
    (fun (d : Diagnostic.t) ->
      if d.severity = Diagnostic.Error then Some (d.code, d.message) else None)
    diags

let probe_ok ctx edits =
  match apply_edits ctx.text edits with
  | None -> None
  | Some edited ->
      let diags, _ =
        Driver_lsp_diag.diagnostics_of ~cache:ctx.cache ~roots:ctx.roots
          ~documents:(edited_documents ctx edited)
          ~uri:ctx.uri ctx.target edited
      in
      (* Every error in the edited copy must already exist in the
         original, with multiplicity: the edit may fix errors, and
         may leave unrelated ones standing, but must not add any. *)
      let rec covered original = function
        | [] -> true
        | key :: rest -> (
            match List.find_opt (fun other -> other = key) original with
            | None -> false
            | Some _ ->
                let rec remove_first = function
                  | [] -> []
                  | head :: tail ->
                      if head = key then tail else head :: remove_first tail
                in
                covered (remove_first original) rest)
      in
      if covered (Lazy.force ctx.original_errors) (error_keys diags) then
        Some edited
      else None

let annotation_actions ctx range =
  Driver_lsp_annotate.sites ~cache:ctx.cache ~roots:ctx.roots
    ~documents:ctx.documents ~uri:ctx.uri ctx.target ctx.text
  |> List.filter (fun (site : Driver_lsp_annotate.site) ->
      overlaps range site.aname_span.Span.start_off site.aname_span.Span.end_off
      || overlaps range site.ainsert site.ainsert)
  |> List.concat_map (fun (site : Driver_lsp_annotate.site) ->
      match site.awritten with
      | None -> (
          (* The insert offset sits right after the pattern or the
             parameter list, where VA writes [name: T] with no space
             before the colon. Match that spelling. *)
          let edits = [ insert site.ainsert (": " ^ site.aty) ] in
          match probe_ok ctx edits with
          | None -> []
          | Some _ ->
              let title =
                match site.akind with
                | `Binding -> "Add type annotation `: " ^ site.aty ^ "`"
                | `Return -> "Add return type `: " ^ site.aty ^ "`"
              in
              [
                action_json ~uri:ctx.uri ~text:ctx.text ~title ~kind:"refactor"
                  edits;
              ])
      | Some (start, stop) -> (
          let edits = [ replace start stop "" ] in
          match probe_ok ctx edits with
          | None -> []
          | Some edited ->
              (* The type must stay the same without the annotation,
                 not merely keep compiling. *)
              let sites =
                Driver_lsp_annotate.sites ~cache:ctx.cache ~roots:ctx.roots
                  ~documents:(edited_documents ctx edited)
                  ~uri:ctx.uri ctx.target edited
              in
              let same_type =
                List.exists
                  (fun (other : Driver_lsp_annotate.site) ->
                    other.aname = site.aname && other.akind = site.akind
                    && other.aty = site.aty && other.awritten = None)
                  sites
              in
              if not same_type then []
              else
                [
                  action_json ~uri:ctx.uri ~text:ctx.text
                    ~title:"Remove redundant type annotation" ~kind:"refactor"
                    edits;
                ]))

(* An expression whose evaluation can move to just before its
   statement without changing what runs: no calls, propagation,
   intrinsics, closures, or control flow, and nothing that can panic
   on its own (indexing, division, remainder, optional unwrap). *)
let rec pure_expr (e : A.expr) =
  match e.edesc with
  | A.Expr_literal _ | A.Expr_null | A.Expr_name _ | A.Expr_dot_shorthand _
  | A.Expr_unreachable ->
      true
  | A.Expr_unary (_, inner) -> pure_expr inner
  | A.Expr_binary (op, a, b) -> (
      match op with
      | A.Div | A.Rem | A.And | A.Or | A.Is_type -> false
      | A.Add | A.Sub | A.Mul | A.Add_wrap | A.Sub_wrap | A.Mul_wrap | A.Add_sat
      | A.Sub_sat | A.Mul_sat | A.Shl | A.Shr | A.Bit_and | A.Bit_xor | A.Bit_or
      | A.Eq | A.Not_eq | A.Lt | A.Le | A.Gt | A.Ge ->
          pure_expr a && pure_expr b)
  | A.Expr_field (inner, _) | A.Expr_tuple_index (inner, _) -> pure_expr inner
  | A.Expr_list elems | A.Expr_vec (_, elems) -> List.for_all pure_expr elems
  | A.Expr_record (_, fields) -> List.for_all (fun (_, v) -> pure_expr v) fields
  | A.Expr_range (a, b, _) ->
      Option.fold ~none:true ~some:pure_expr a
      && Option.fold ~none:true ~some:pure_expr b
  | A.Expr_call _ | A.Expr_index _ | A.Expr_slice _ | A.Expr_propagate _
  | A.Expr_unwrap_optional _ | A.Expr_block _ | A.Expr_if _ | A.Expr_switch _
  | A.Expr_while _ | A.Expr_closure _ | A.Expr_intrinsic _ | A.Expr_type _
  | A.Expr_unsafe _ | A.Expr_comptime _ | A.Expr_asm _ | A.Expr_invalid ->
      false

let composite (e : A.expr) =
  match e.edesc with
  | A.Expr_literal _ | A.Expr_null | A.Expr_name _ | A.Expr_dot_shorthand _
  | A.Expr_unreachable | A.Expr_invalid | A.Expr_type _ ->
      false
  | _ -> true

type extract_candidate = {
  cexpr : A.expr;
  cstmt : A.stmt;
  choistable : bool;
  cwhole : bool;
      (** The expression is the whole return value, assignment value, or
          statement expression, so even a call can move. *)
}

let extract_candidates file =
  let acc = ref [] in
  let rec expr ~stmt ~hoistable ~whole (e : A.expr) =
    acc :=
      { cexpr = e; cstmt = stmt; choistable = hoistable; cwhole = whole }
      :: !acc;
    let inner = expr ~stmt ~hoistable ~whole:false in
    let guarded = expr ~stmt ~hoistable:false ~whole:false in
    match e.edesc with
    | A.Expr_literal _ | A.Expr_null | A.Expr_name _ | A.Expr_dot_shorthand _
    | A.Expr_type _ | A.Expr_unreachable | A.Expr_invalid ->
        ()
    | A.Expr_unary (_, a) | A.Expr_propagate a | A.Expr_unwrap_optional a ->
        inner a
    | A.Expr_binary (op, a, b) -> (
        inner a;
        match op with A.And | A.Or -> guarded b | _ -> inner b)
    | A.Expr_range (a, b, _) ->
        Option.iter inner a;
        Option.iter inner b
    | A.Expr_call (callee, args) ->
        inner callee;
        List.iter (fun (arg : A.arg) -> inner arg.arg_expr) args
    | A.Expr_field (a, _) | A.Expr_tuple_index (a, _) -> inner a
    | A.Expr_index (a, b) ->
        inner a;
        inner b
    | A.Expr_slice (a, lo, hi, _) ->
        inner a;
        Option.iter inner lo;
        Option.iter inner hi
    | A.Expr_list elems | A.Expr_vec (_, elems) -> List.iter inner elems
    | A.Expr_record (_, fields) -> List.iter (fun (_, v) -> inner v) fields
    | A.Expr_block block | A.Expr_unsafe block | A.Expr_comptime block ->
        block_ block
    | A.Expr_if if_ -> (
        guarded if_.if_cond;
        block_ if_.if_then;
        match if_.if_else with
        | None -> ()
        | Some (A.Else_block block) -> block_ block
        | Some (A.Else_if inner_e) -> guarded inner_e)
    | A.Expr_switch (scrutinee, arms) ->
        guarded scrutinee;
        List.iter
          (fun (arm : A.arm) ->
            Option.iter guarded arm.arm_guard;
            block_ arm.arm_body)
          arms
    | A.Expr_while (_, cond, _, body) ->
        guarded cond;
        block_ body
    | A.Expr_closure (_, body) -> block_ body
    | A.Expr_intrinsic (_, args) -> List.iter inner args
    | A.Expr_asm (_, operands) -> List.iter (fun (v, _) -> inner v) operands
  and block_ (block : A.block) = List.iter stmt block.bstmts
  and stmt (stmt : A.stmt) =
    match stmt.sdesc with
    | A.Stmt_decl item -> item_ item
    | A.Stmt_expr e -> expr ~stmt ~hoistable:true ~whole:true e
    | A.Stmt_assign (_, _, value) ->
        expr ~stmt ~hoistable:true ~whole:true value
    | A.Stmt_return e | A.Stmt_break (_, e) ->
        Option.iter (expr ~stmt ~hoistable:true ~whole:true) e
    | A.Stmt_defer e | A.Stmt_errdefer e ->
        expr ~stmt ~hoistable:false ~whole:false e
    | A.Stmt_continue _ | A.Stmt_invalid -> ()
    | A.Stmt_for (_, _, iterable, body) ->
        expr ~stmt ~hoistable:false ~whole:false iterable;
        block_ body
  and item_ (item : A.item) =
    match item.idesc with
    | A.Item_fn fn -> Option.iter block_ fn.fbody
    | A.Item_binding binding ->
        (* Extracting a whole initializer only renames the binding. *)
        Option.iter
          (fun init ->
            let fake_stmt =
              { A.sdesc = A.Stmt_decl item; sspan = item.ispan; sdocs = [] }
            in
            expr ~stmt:fake_stmt ~hoistable:false ~whole:false init)
          binding.binit
    | A.Item_test test -> block_ test.test_body
    | A.Item_comptime (_, e) ->
        let fake_stmt =
          { A.sdesc = A.Stmt_decl item; sspan = item.ispan; sdocs = [] }
        in
        expr ~stmt:fake_stmt ~hoistable:false ~whole:false e
    | A.Item_struct _ | A.Item_enum _ | A.Item_type_alias _ | A.Item_invalid ->
        ()
  in
  List.iter item_ file.A.fitems;
  !acc

let fresh_name ctx base =
  let taken name =
    let rec contains i =
      i + String.length name <= String.length ctx.text
      && (String.sub ctx.text i (String.length name) = name || contains (i + 1))
    in
    contains 0
  in
  if not (taken base) then base
  else
    let rec go n =
      let candidate = base ^ "_" ^ string_of_int n in
      if taken candidate then go (n + 1) else candidate
    in
    go 1

let extract_action ctx (range : int * int) =
  let lo, hi = range in
  if lo >= hi then []
  else
    let lo =
      let rec skip i =
        if
          i < hi
          && (ctx.text.[i] = ' '
             || ctx.text.[i] = '\t'
             || ctx.text.[i] = '\n'
             || ctx.text.[i] = '\r')
        then skip (i + 1)
        else i
      in
      skip lo
    in
    let hi =
      let rec skip i =
        if
          i > lo
          && (ctx.text.[i - 1] = ' '
             || ctx.text.[i - 1] = '\t'
             || ctx.text.[i - 1] = '\n'
             || ctx.text.[i - 1] = '\r')
        then skip (i - 1)
        else i
      in
      skip hi
    in
    match
      List.find_opt
        (fun candidate ->
          candidate.cexpr.espan.Span.start_off = lo
          && candidate.cexpr.espan.Span.end_off = hi
          && candidate.choistable && composite candidate.cexpr
          && (candidate.cwhole || pure_expr candidate.cexpr))
        (extract_candidates ctx.file)
    with
    | None -> []
    | Some candidate -> (
        let stmt_start = candidate.cstmt.sspan.Span.start_off in
        let stmt_line = line_start ctx.text stmt_start in
        if String.trim (slice ctx.text stmt_line stmt_start) <> "" then []
        else
          let name = fresh_name ctx "extracted" in
          let indent = indent_of ctx.text stmt_start in
          let expr_text = slice ctx.text lo hi in
          let edits =
            [
              insert stmt_line
                (indent ^ "const " ^ name ^ " = " ^ expr_text ^ "\n");
              replace lo hi name;
            ]
          in
          match probe_ok ctx edits with
          | None -> []
          | Some _ ->
              [
                action_json ~uri:ctx.uri ~text:ctx.text
                  ~title:("Extract variable `" ^ name ^ "`")
                  ~kind:"refactor.extract" edits;
              ])

type inline_candidate = {
  iname : string;
  iname_span : Span.t;
  iinit : A.expr;
  idelete : (int * int) option;
}

let inline_candidates ctx =
  let acc = ref [] in
  let add_binding ~delete_span (binding : A.binding) =
    match (binding.bpattern.pat_desc, binding.binit) with
    | A.Pat_name id, Some init
      when binding.bvis = A.Private
           && import_literal_of binding = None
           && pure_expr init && composite init ->
        acc :=
          {
            iname = id.name;
            iname_span = id.nspan;
            iinit = init;
            idelete = delete_span;
          }
          :: !acc
    | _ -> ()
  in
  let rec block_ (block : A.block) = List.iter stmt block.bstmts
  and stmt (stmt : A.stmt) =
    match stmt.sdesc with
    | A.Stmt_decl item ->
        (match item.idesc with
        | A.Item_binding binding ->
            add_binding
              ~delete_span:
                (delete_lines_span ctx.text ~with_leading:false
                   stmt.sspan.Span.start_off stmt.sspan.Span.end_off)
              binding
        | _ -> ());
        item_ item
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
    | A.Expr_binary (_, a, b) ->
        expr a;
        expr b
    | A.Expr_call (callee, args) ->
        expr callee;
        List.iter (fun (arg : A.arg) -> expr arg.arg_expr) args
    | _ -> ()
  and item_ (item : A.item) =
    match item.idesc with
    | A.Item_fn fn -> Option.iter block_ fn.fbody
    | A.Item_test test -> block_ test.test_body
    | _ -> ()
  in
  List.iter
    (fun (item : A.item) ->
      (match item.idesc with
      | A.Item_binding binding ->
          add_binding
            ~delete_span:
              (delete_lines_span ctx.text ~with_leading:true
                 item.ispan.Span.start_off item.ispan.Span.end_off)
            binding
      | _ -> ());
      item_ item)
    ctx.file.A.fitems;
  !acc

let reassigned ctx name =
  let found = ref false in
  let rec block_ (block : A.block) = List.iter stmt block.bstmts
  and stmt (stmt : A.stmt) =
    (match stmt.sdesc with
    | A.Stmt_assign (A.Target_expr { A.edesc = A.Expr_name [ id ]; _ }, _, _)
      when id.name = name ->
        found := true
    | _ -> ());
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
  List.iter item_ ctx.file.A.fitems;
  !found

let inline_actions ctx range =
  inline_candidates ctx
  |> List.filter (fun candidate ->
      overlaps range candidate.iname_span.Span.start_off
        candidate.iname_span.Span.end_off)
  |> List.concat_map (fun candidate ->
      match candidate.idelete with
      | None -> []
      | Some (delete_start, delete_stop) -> (
          if reassigned ctx candidate.iname then []
          else
            match
              Driver_lsp_refs.target_at ~roots:ctx.roots
                ~documents:ctx.documents ~target:ctx.target ctx.uri ctx.text
                candidate.iname_span.Span.start_off
            with
            | None -> []
            | Some info -> (
                let occurrences =
                  Driver_lsp_refs.occurrences_of ~roots:ctx.roots
                    ~documents:ctx.documents ~target:ctx.target ctx.uri ctx.text
                    info
                  |> List.filter (fun occurrence ->
                      occurrence.Driver_lsp_refs.ouri = ctx.uri
                      && occurrence.oreplacement = Driver_lsp_refs.Plain
                      && fst occurrence.ospan
                         <> candidate.iname_span.Span.start_off)
                in
                match occurrences with
                | [ use ] -> (
                    let init_text =
                      slice ctx.text candidate.iinit.espan.Span.start_off
                        candidate.iinit.espan.Span.end_off
                    in
                    let replacement =
                      match candidate.iinit.edesc with
                      | A.Expr_name _ | A.Expr_literal _ | A.Expr_field _ ->
                          init_text
                      | _ -> "(" ^ init_text ^ ")"
                    in
                    let use_start, use_stop = use.ospan in
                    if use_start < delete_stop && delete_start < use_stop then
                      []
                    else
                      let edits =
                        [
                          replace delete_start delete_stop "";
                          replace use_start use_stop replacement;
                        ]
                      in
                      match probe_ok ctx edits with
                      | None -> []
                      | Some _ ->
                          [
                            action_json ~uri:ctx.uri ~text:ctx.text
                              ~title:
                                ("Inline variable `" ^ candidate.iname ^ "`")
                              ~kind:"refactor.inline" edits;
                          ])
                | _ -> [])))

let refactor_actions ~cache ~roots ~documents ~uri target text ~range =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let original_errors =
    lazy
      (let diags, _ =
         Driver_lsp_diag.diagnostics_of ~cache ~roots ~documents ~uri target
           text
       in
       error_keys diags)
  in
  let ctx =
    { cache; roots; documents; uri; target; text; file; original_errors }
  in
  annotation_actions ctx range
  @ extract_action ctx range @ inline_actions ctx range
