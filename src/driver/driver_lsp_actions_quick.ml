open Va_base
module A = Va_syntax.Ast
open Driver_lsp_decls
open Driver_lsp_action_edit

(* Quick fixes: one honest mechanical fix per diagnostic shape, or
   none. A fix is offered only when the edit is determined by the
   diagnostic and the source around it: removing an unused import,
   renaming an unused binding with a leading underscore, correcting
   a name to the one near candidate, importing the module that
   exports a missing name, adding the switch arms the compiler
   named (with an [unreachable] placeholder body, which typechecks
   as any type and says plainly that the arm is not written yet),
   adding a placeholder return value, or deleting a statement that
   follows a diverging one. Anything that needs a guess about intent
   gets no fix. *)

let unused_fix ctx (d : Diagnostic.t) =
  match backtick_name d.message with
  | None -> []
  | Some name ->
      if starts_with "unused import" d.message then
        match top_item_at_name ctx d with
        | Some item -> (
            match delete_item ctx item with
            | Some (start, stop) ->
                [
                  action ctx
                    ("Remove unused import `" ^ name ^ "`")
                    d
                    [ replace start stop "" ];
                ]
            | None -> [])
        | None -> []
      else if starts_with "unused function" d.message then
        match top_item_at_name ctx d with
        | Some item -> (
            match delete_item ctx item with
            | Some (start, stop) ->
                [
                  action ctx
                    ("Remove unused function `" ^ name ^ "`")
                    d
                    [ replace start stop "" ];
                ]
            | None -> [])
        | None -> []
      else if
        starts_with "unused constant" d.message
        || starts_with "unused parameter" d.message
        || starts_with "unused variable" d.message
      then
        let kind =
          if starts_with "unused constant" d.message then "constant"
          else if starts_with "unused variable" d.message then "variable"
          else "parameter"
        in
        [
          action ctx
            ("Rename unused " ^ kind ^ " `" ^ name ^ "` to `_" ^ name ^ "`")
            d
            [ replace d.span.Span.start_off d.span.Span.end_off ("_" ^ name) ];
        ]
      else []

let import_edit_of ctx (candidate : Driver_lsp_autoimport.candidate) =
  match candidate.cimport with
  | None -> []
  | Some (line, binding) ->
      let offset =
        ctx.text |> String.split_on_char '\n'
        |> List.filteri (fun i _ -> i < line)
        |> List.fold_left (fun acc l -> acc + String.length l + 1) 0
      in
      [ insert offset binding ]

let unknown_name_fix ctx (d : Diagnostic.t) =
  (* The compiler names the import to add for an unimported module:
     [const collections = @import("collections")]. *)
  let import_hint =
    let needle = "Import it first: `const " in
    let rec find i =
      if i + String.length needle > String.length d.message then None
      else if String.sub d.message i (String.length needle) = needle then
        Some (i + String.length needle)
      else find (i + 1)
    in
    match find 0 with
    | None -> None
    | Some start -> (
        match String.index_from_opt d.message start '`' with
        | Some stop ->
            Some ("const " ^ String.sub d.message start (stop - start))
        | None -> None)
  in
  match import_hint with
  | Some binding -> (
      (* binding is [const alias = @import("literal")] *)
      match String.split_on_char ' ' binding with
      | [ "const"; alias; "="; _ ] ->
          let literal =
            match
              (String.index_opt binding '"', String.rindex_opt binding '"')
            with
            | Some first, Some last when last > first ->
                String.sub binding (first + 1) (last - first - 1)
            | _ -> alias
          in
          let line, text =
            Driver_lsp_autoimport.import_insertion ctx.text alias literal
          in
          let offset =
            ctx.text |> String.split_on_char '\n'
            |> List.filteri (fun i _ -> i < line)
            |> List.fold_left (fun acc l -> acc + String.length l + 1) 0
          in
          [
            action ctx ("Add import `" ^ binding ^ "`") d [ insert offset text ];
          ]
      | _ -> [])
  | None ->
      let written = slice ctx.text d.span.Span.start_off d.span.Span.end_off in
      if not (is_ident written) then []
      else
        let typo =
          let own =
            declarations ~uri:ctx.uri ctx.target ctx.text
            |> List.map (fun decl -> decl.dname)
          in
          let local =
            locals ~uri:ctx.uri ctx.target ctx.text
            |> List.filter (fun decl ->
                decl.dfull.Span.start_off <= d.span.Span.start_off
                && d.span.Span.end_off <= decl.dfull.Span.end_off)
            |> List.map (fun decl -> decl.dname)
          in
          let aliases =
            import_bindings ctx.target ctx.text
            |> List.map (fun (alias, _, _) -> alias)
          in
          match typo_candidate written (own @ local @ aliases) with
          | Some candidate ->
              [
                action ctx
                  ("Change `" ^ written ^ "` to `" ^ candidate ^ "`")
                  d
                  [
                    replace d.span.Span.start_off d.span.Span.end_off candidate;
                  ];
              ]
          | None -> []
        in
        let imports =
          Driver_lsp_autoimport.candidates_for_name ~roots:ctx.roots
            ~documents:ctx.documents ~uri:ctx.uri ctx.target ctx.text written
          |> List.map (fun candidate ->
              let title =
                match candidate.Driver_lsp_autoimport.cimport with
                | Some _ ->
                    "Import \"" ^ candidate.cliteral ^ "\" and use `"
                    ^ candidate.cqualified ^ "`"
                | None -> "Use `" ^ candidate.cqualified ^ "`"
              in
              action ctx title d
                (import_edit_of ctx candidate
                @ [
                    replace d.span.Span.start_off d.span.Span.end_off
                      candidate.cqualified;
                  ]))
        in
        typo @ imports

let unknown_type_fix ctx (d : Diagnostic.t) =
  match backtick_name d.message with
  | Some name when starts_with "unknown type" d.message -> (
      let written = slice ctx.text d.span.Span.start_off d.span.Span.end_off in
      if written <> name then []
      else
        let own =
          declarations ~uri:ctx.uri ctx.target ctx.text
          |> List.filter (fun decl ->
              match decl.dkind with
              | KStruct | KEnum | KType -> true
              | KFn | KConst | KVar | KField | KVariant | KModule | KParam
              | KTest ->
                  false)
          |> List.map (fun decl -> decl.dname)
        in
        let imported =
          import_bindings ctx.target ctx.text
          |> List.concat_map (fun (alias, _, _) ->
              Driver_lsp_resolve.module_members ~roots:ctx.roots
                ~documents:ctx.documents ~uri:ctx.uri ctx.target ctx.text alias
              |> List.filter (fun decl ->
                  match decl.dkind with
                  | KStruct | KEnum | KType -> true
                  | KFn | KConst | KVar | KField | KVariant | KModule | KParam
                  | KTest ->
                      false)
              |> List.map (fun decl -> alias ^ "." ^ decl.dname))
        in
        (* A qualified candidate replaces the whole written name, so
           only bare names compete with bare names here. *)
        let bare_imported =
          List.filter_map
            (fun qualified ->
              match String.split_on_char '.' qualified with
              | [ _; member ] -> Some member
              | _ -> None)
            imported
        in
        match typo_candidate name (own @ bare_imported @ builtin_types) with
        | Some candidate ->
            [
              action ctx
                ("Change `" ^ name ^ "` to `" ^ candidate ^ "`")
                d
                [ replace d.span.Span.start_off d.span.Span.end_off candidate ];
            ]
        | None -> [])
  | Some _ | None -> []

(* Replace the last segment of the dotted or shorthand name the
   diagnostic spans, when one candidate is confidently near. *)
let last_segment_fix ctx (d : Diagnostic.t) member candidates =
  match typo_candidate member candidates with
  | None -> []
  | Some candidate ->
      let stop = d.span.Span.end_off in
      let start = stop - String.length member in
      if slice ctx.text start stop <> member then []
      else
        [
          action ctx
            ("Change `" ^ member ^ "` to `" ^ candidate ^ "`")
            d
            [ replace start stop candidate ];
        ]

let member_fix ctx (d : Diagnostic.t) =
  let written = slice ctx.text d.span.Span.start_off d.span.Span.end_off in
  if starts_with "module `" d.message then
    match String.split_on_char '.' written with
    | alias :: (_ :: _ as rest) ->
        let member = List.hd (List.rev rest) in
        let candidates =
          Driver_lsp_resolve.module_members ~roots:ctx.roots
            ~documents:ctx.documents ~uri:ctx.uri ctx.target ctx.text alias
          |> List.map (fun decl -> decl.dname)
        in
        last_segment_fix ctx d member candidates
    | _ -> []
  else if
    String.length d.message > 0
    &&
    let needle = "is not a variant of" in
    let rec contains i =
      i + String.length needle <= String.length d.message
      && (String.sub d.message i (String.length needle) = needle
         || contains (i + 1))
    in
    contains 0
  then
    match backtick_name d.message with
    | None -> []
    | Some member ->
        let variants_of (decl : decl) =
          decl.dchildren |> List.map (fun child -> child.dname)
        in
        let candidates =
          if starts_with "." written then
            Driver_lsp_infer.expected_enums_at ~roots:ctx.roots
              ~documents:ctx.documents ~uri:ctx.uri ctx.target ctx.text
              d.span.Span.start_off
            |> List.concat_map variants_of
          else
            match String.split_on_char '.' written with
            | _ :: _ :: _ as parts -> (
                let prefix = List.rev (List.tl (List.rev parts)) in
                match
                  Driver_lsp_resolve.resolve_type_path ~roots:ctx.roots
                    ~documents:ctx.documents ~uri:ctx.uri ctx.target ctx.text
                    prefix
                with
                | Some decl -> variants_of decl
                | None -> [])
            | _ -> []
        in
        last_segment_fix ctx d member candidates
  else if
    let needle = "has no field" in
    let rec contains i =
      i + String.length needle <= String.length d.message
      && (String.sub d.message i (String.length needle) = needle
         || contains (i + 1))
    in
    contains 0
  then
    match (backtick_name d.message, expr_at_span ctx d) with
    | Some member, Some { A.edesc = A.Expr_field (receiver, _); _ } -> (
        match
          Driver_lsp_infer.receiver_members ~cache:ctx.cache ~roots:ctx.roots
            ~documents:ctx.documents ~uri:ctx.uri ctx.target ctx.text
            ~receiver_start:receiver.espan.Span.start_off
            ~receiver_end:receiver.espan.Span.end_off
            ~partial_end:d.span.Span.end_off ~chain:(chain_of_expr receiver)
        with
        | Some (Driver_lsp_infer.Decls (decls, _)) ->
            last_segment_fix ctx d member
              (List.map (fun decl -> decl.dname) decls)
        | Some (Driver_lsp_infer.Record_fields fields) ->
            last_segment_fix ctx d member (List.map fst fields)
        | Some (Driver_lsp_infer.Builtin_len _) ->
            last_segment_fix ctx d member [ "len" ]
        | Some (Driver_lsp_infer.Tuple_indices indices) ->
            last_segment_fix ctx d member (List.map fst indices)
        | None -> [])
    | _ -> []
  else []

let return_fix ctx (d : Diagnostic.t) =
  if starts_with "missing return value" d.message then
    if slice ctx.text d.span.Span.start_off d.span.Span.end_off = "return" then
      [
        action ctx "Add placeholder return value `unreachable`" d
          [
            replace d.span.Span.start_off d.span.Span.end_off
              "return unreachable";
          ];
      ]
    else []
  else if
    let needle = "can finish without returning" in
    let rec contains i =
      i + String.length needle <= String.length d.message
      && (String.sub d.message i (String.length needle) = needle
         || contains (i + 1))
    in
    contains 0
  then
    match top_item_at_name ctx d with
    | Some { A.idesc = A.Item_fn fn; _ } -> (
        match fn.fbody with
        | Some body ->
            let close = body.bspan.Span.end_off - 1 in
            if close < 0 || ctx.text.[close] <> '}' then []
            else
              let indent = indent_of ctx.text body.bspan.Span.start_off in
              let close_line = line_start ctx.text close in
              if String.trim (slice ctx.text close_line close) = "" then
                [
                  action ctx "Add placeholder `return unreachable` at the end" d
                    [ insert close_line (indent ^ "    return unreachable\n") ];
                ]
              else
                [
                  action ctx "Add placeholder `return unreachable` at the end" d
                    [
                      insert close
                        ("\n" ^ indent ^ "    return unreachable\n" ^ indent);
                    ];
                ]
        | None -> [])
    | _ -> []
  else []

let unreachable_fix ctx (d : Diagnostic.t) =
  (* Only a statement directly after a diverging statement in the
     same block is provably the unreachable one; the diagnostic
     span is an instruction span inside it. *)
  (* Syntactic divergence only: the compiler diagnostic proves the
     statement is dead, this only proves the previous statement is
     the reason, so removing the dead one cannot delete reachable
     code. A call to a user [never] function is not visible here
     and gets no fix rather than a guessed one. *)
  let rec expr_diverges (e : A.expr) =
    match e.edesc with
    | A.Expr_unreachable -> true
    | A.Expr_call ({ A.edesc = A.Expr_name [ { A.name = "panic"; _ } ]; _ }, _)
      ->
        true
    | A.Expr_block block | A.Expr_unsafe block -> block_diverges block
    | A.Expr_if if_ -> (
        block_diverges if_.if_then
        &&
        match if_.if_else with
        | Some (A.Else_block block) -> block_diverges block
        | Some (A.Else_if inner) -> expr_diverges inner
        | None -> false)
    | A.Expr_switch (_, arms) ->
        arms <> []
        && List.for_all (fun (arm : A.arm) -> block_diverges arm.arm_body) arms
    | A.Expr_while (label, cond, None, body) -> (
        match cond.edesc with
        | A.Expr_literal { A.lkind = A.Lit_bool; ltext = "true"; _ } ->
            not (block_breaks label body)
        | _ -> false)
    | _ -> false
  and block_diverges (block : A.block) = List.exists stmt_diverges block.bstmts
  and stmt_diverges (stmt : A.stmt) =
    match stmt.sdesc with
    | A.Stmt_return _ | A.Stmt_break _ | A.Stmt_continue _ -> true
    | A.Stmt_expr e -> expr_diverges e
    | A.Stmt_decl { A.idesc = A.Item_binding { binit = Some init; _ }; _ } ->
        expr_diverges init
    | A.Stmt_assign (_, _, rhs) -> expr_diverges rhs
    | _ -> false
  and block_breaks label (block : A.block) =
    List.exists
      (fun (stmt : A.stmt) ->
        match stmt.sdesc with
        | A.Stmt_break (break_label, _) -> (
            match (label, break_label) with
            | Some wanted, Some actual -> wanted.A.name = actual.A.name
            | None, None -> true
            | _ -> false)
        | _ -> false)
      block.bstmts
  in
  let diverging = stmt_diverges in
  let found = ref None in
  let rec block_ (block : A.block) =
    let rec go = function
      | prev :: (stmt :: _ as rest) ->
          if
            diverging prev
            && stmt.sspan.Span.start_off <= d.span.Span.start_off
            && d.span.Span.start_off < stmt.sspan.Span.end_off
          then found := Some stmt;
          go rest
      | _ -> ()
    in
    go block.bstmts;
    List.iter stmt_ block.bstmts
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
  match !found with
  | None -> []
  | Some stmt -> (
      match
        delete_lines_span ctx.text ~with_leading:false stmt.sspan.Span.start_off
          stmt.sspan.Span.end_off
      with
      | Some (start, stop) ->
          [
            action ctx "Remove unreachable statement" d
              [ replace start stop "" ];
          ]
      | None -> [])

(* Remove a redundant cast, keeping the argument expression exactly
   as written: the diagnostic span covers [T(arg)], so the argument
   is the text between the first [(] and the last [)] of the span. *)
let redundant_cast_fix ctx (d : Diagnostic.t) =
  let start = d.span.Span.start_off in
  let stop = d.span.Span.end_off in
  if start < 0 || stop > String.length ctx.text || stop <= start then []
  else
    let text = String.sub ctx.text start (stop - start) in
    match (String.index_opt text '(', String.rindex_opt text ')') with
    | Some open_at, Some close_at when close_at > open_at + 1 ->
        let arg =
          String.trim (String.sub text (open_at + 1) (close_at - open_at - 1))
        in
        if arg = "" then []
        else [ action ctx "Remove redundant cast" d [ replace start stop arg ] ]
    | _ -> []

(* Quick-fix registry, keyed by diagnostic code family. A fix is a
   function from the diagnostic to zero or more actions; returning []
   means the diagnostic shape has no honest mechanical fix. To wire a
   new lint, add one row: [Exact "W0013"] for one code, or
   [Prefix "W001"] for a family sharing a fix. Rows are tried in
   order and the first matching family wins, so exact rows belong
   before the prefix that would also match them. A registry fix
   that needs the surrounding text (moving an inline import,
   dropping a redundant [else]) wins over the diagnostic's own fix
   payload; families with only a payload (identity operation,
   needless [var], unnecessary [unsafe], and the rest) fall through
   to it, which is the same edit [va lint --fix] applies. *)
type fix_family = Exact of string | Prefix of string

let fix_registry :
    (fix_family * (context -> Diagnostic.t -> Driver_lsp_json.json list)) list =
  [
    (Exact "W0001", unused_fix);
    (Exact "W0004", Driver_lsp_actions_lint.dead_store_fix);
    (Exact "W0008", Driver_lsp_actions_lint.unreachable_arm_fix);
    (Exact "W0009", Driver_lsp_actions_lint.self_assignment_fix);
    (Exact "W0012", redundant_cast_fix);
    (Exact "W0014", Driver_lsp_actions_lint.duplicate_condition_fix);
    (Exact "W0020", Driver_lsp_actions_lint.redundant_else_fix);
    (Exact "W0024", Driver_lsp_actions_lint.redundant_pub_fix);
    (Exact "W0026", Driver_lsp_actions_lint.inline_import_fix);
    (Exact "E0200", unknown_name_fix);
    (Exact "E0202", member_fix);
    (Exact "E0203", member_fix);
    (Exact "E0316", Driver_lsp_actions_switch.switch_fix);
    (Exact "E0314", return_fix);
    (Exact "E0320", unknown_type_fix);
    (Exact "W0503", unreachable_fix);
    (Exact "E0503", unreachable_fix);
  ]

let fixes_for ctx (d : Diagnostic.t) =
  let registry_fixes =
    fix_registry
    |> List.find_opt (fun (family, _) ->
        match family with
        | Exact code -> code = d.code
        | Prefix prefix -> String.starts_with ~prefix d.code)
    |> function
    | Some (_, fix) -> fix ctx d
    | None -> []
  in
  match registry_fixes with
  | _ :: _ as fixes -> fixes
  | [] -> Driver_lsp_actions_lint.payload_fix ctx d

let diagnostics ctx =
  let found, _ =
    Driver_lsp_diag.diagnostics_of ~cache:ctx.cache ~roots:ctx.roots
      ~documents:ctx.documents ~uri:ctx.uri ctx.target ctx.text
  in
  found

let quick_fixes ~cache ~roots ~documents ~uri target text ~range =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let ctx = { cache; roots; documents; uri; target; text; file } in
  diagnostics ctx
  |> List.filter (fun (d : Diagnostic.t) ->
      d.span.Span.file_id >= 0
      && (overlaps range d.span.Span.start_off d.span.Span.end_off
         (* A cursor anywhere on the diagnostic's line counts: the
            span can be one instruction inside the statement the
            fix removes, as with unreachable code. *)
         || overlaps range
              (line_start text d.span.Span.start_off)
              (line_end text d.span.Span.end_off)))
  |> List.concat_map (fixes_for ctx)

(* The safe subset for source.fixAll: removing unused imports cannot
   change what the program does. Typo corrections, placeholder arms,
   and deletions of functions or statements are choices, not fixes
   to apply in bulk. *)
let fix_all ~cache ~roots ~documents ~uri target text =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let ctx = { cache; roots; documents; uri; target; text; file } in
  let edits =
    diagnostics ctx
    |> List.filter (fun (d : Diagnostic.t) ->
        d.code = "W0001" && starts_with "unused import" d.message)
    |> List.filter_map (fun (d : Diagnostic.t) ->
        match top_item_at_name ctx d with
        | Some item ->
            Option.map
              (fun (start, stop) -> replace start stop "")
              (delete_item ctx item)
        | None -> None)
  in
  match edits with
  | [] -> []
  | _ ->
      [
        action_json ~uri ~text ~title:"Fix all safe problems"
          ~kind:"source.fixAll" edits;
      ]
