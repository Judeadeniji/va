open Va_base
open Driver_lsp_json
open Driver_lsp_decls
open Driver_lsp_resolve

let location_json uri text start stop =
  JObj
    [ ("uri", JStr uri); ("range", Driver_lsp_pos.range_json text start stop) ]

let decl_location ~documents (decl : decl) =
  if decl.dspan = Span.dummy then None
  else
    match text_of_uri ~documents decl.duri with
    | Some decl_text ->
        Some
          (location_json decl.duri decl_text decl.dspan.Span.start_off
             decl.dspan.end_off)
    | None -> None

(* Ctrl-click mapping for imports, ruled by the user: a binding
   use goes to the [const h = @import("helpers")] line (the
   definition), the import string itself goes to the module file,
   and a member goes to the member's definition in that module.
   An [alias] changes the spelling only, never these locations. *)
let definition_location ~documents (decl : decl) = decl_location ~documents decl

(* The import binding whose literal contains [offset], with the
   literal's content span (inside the quotes). *)
let import_literal_at target text offset =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let module A = Va_syntax.Ast in
  List.find_map
    (fun (item : A.item) ->
      match item.idesc with
      | A.Item_binding b -> (
          match b.binit with
          | Some
              {
                A.edesc =
                  A.Expr_intrinsic
                    ( { A.name = "import"; _ },
                      [ { A.edesc = A.Expr_literal lit; espan; _ } ] );
                _;
              }
            when espan.Span.start_off <= offset && offset < espan.Span.end_off
            ->
              let raw = lit.ltext in
              let n = String.length raw in
              if n >= 2 && raw.[0] = '"' && raw.[n - 1] = '"' then
                Some
                  ( String.sub raw 1 (n - 2),
                    (espan.Span.start_off + 1, espan.Span.end_off - 1) )
              else None
          | _ -> None)
      | _ -> None)
    file.fitems

(* How an aliased import names its target in hover: the resolved
   package identity when expansion lands on a bare package name
   (however the target was spelled), else the target as written. *)
let alias_target_name written resolved =
  if
    resolved <> written
    && (not (String.contains resolved '/'))
    && not (String.starts_with ~prefix:"." resolved)
  then resolved
  else written

(* The alias identification line for a module declaration, empty
   when the import literal is not a declared [alias]. *)
let alias_note (decl : decl) =
  match decl.dimport with
  | None -> ""
  | Some literal -> (
      match
        Driver_modules.alias_info ~from_file:(path_of_uri decl.duri) literal
      with
      | None -> ""
      | Some (name, written, resolved) ->
          let target = alias_target_name written resolved in
          let spelled =
            if target = written then "" else " (`" ^ written ^ "`)"
          in
          "\n\nAlias for `" ^ target ^ "`" ^ spelled
          ^ ", declared in `va.toml` `[alias]`: `" ^ name ^ " = \"" ^ written
          ^ "\"`")

(* Member hover for tuple index and index expressions: [pair.0] and
   [arr[0]] have no declaration to resolve to, so the hover is the
   member type the typechecker gave the expression, labelled with
   the source text. Only the index part triggers it; hovering the
   receiver still resolves the receiver. *)
let member_hover ~cache ~roots ~documents ~target ~uri text offset =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let best = ref None in
  let consider (e : Va_syntax.Ast.expr) index_start =
    if index_start <= offset && offset < e.espan.Span.end_off then
      match !best with
      | Some (span, _)
        when span.Span.end_off - span.Span.start_off
             <= e.espan.Span.end_off - e.espan.Span.start_off ->
          ()
      | _ -> best := Some (e.espan, index_start)
  in
  let module A = Va_syntax.Ast in
  let rec expr (e : A.expr) =
    match e.edesc with
    | A.Expr_tuple_index (inner, _) ->
        consider e (inner.espan.Span.end_off + 1);
        expr inner
    | A.Expr_index (inner, index) ->
        consider e inner.espan.Span.end_off;
        expr inner;
        expr index
    | A.Expr_literal _ | A.Expr_null | A.Expr_name _ | A.Expr_dot_shorthand _
    | A.Expr_type _ | A.Expr_unreachable | A.Expr_invalid ->
        ()
    | A.Expr_unary (_, inner)
    | A.Expr_propagate inner
    | A.Expr_unwrap_optional inner
    | A.Expr_field (inner, _) ->
        expr inner
    | A.Expr_binary (_, a, b) ->
        expr a;
        expr b
    | A.Expr_range (a, b, _) ->
        Option.iter expr a;
        Option.iter expr b
    | A.Expr_slice (a, lo, hi, _) ->
        consider e a.espan.Span.end_off;
        expr a;
        Option.iter expr lo;
        Option.iter expr hi
    | A.Expr_call (callee, args) ->
        expr callee;
        List.iter (fun (arg : A.arg) -> expr arg.arg_expr) args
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
    | A.Stmt_assign (_, _, e) -> expr e
    | A.Stmt_return e | A.Stmt_break (_, e) -> Option.iter expr e
    | A.Stmt_continue _ | A.Stmt_invalid -> ()
    | A.Stmt_for (_, _, iterable, body) ->
        expr iterable;
        block_ body
  and item_ (item : A.item) =
    match item.idesc with
    | A.Item_fn f -> Option.iter block_ f.fbody
    | A.Item_binding b -> Option.iter expr b.binit
    | A.Item_test t -> block_ t.test_body
    | A.Item_comptime (_, e) -> expr e
    | A.Item_struct _ | A.Item_enum _ | A.Item_type_alias _ | A.Item_invalid ->
        ()
  in
  List.iter item_ file.fitems;
  match !best with
  | None -> None
  | Some (span, index_start) -> (
      match
        Driver_lsp_types.member_ty_at ~cache ~roots ~documents ~uri target text
          span
      with
      | None -> None
      | Some rendered ->
          let label =
            String.sub text span.Span.start_off
              (span.Span.end_off - span.Span.start_off)
            |> String.split_on_char '\n' |> List.map String.trim
            |> String.concat " "
          in
          let label =
            if String.length label > 60 then String.sub label 0 57 ^ "..."
            else label
          in
          Some
            (JObj
               [
                 ( "contents",
                   JObj
                     [
                       ("kind", JStr "markdown");
                       ( "value",
                         JStr ("```va\n" ^ label ^ ": " ^ rendered ^ "\n```") );
                     ] );
                 ( "range",
                   Driver_lsp_pos.range_json text index_start span.Span.end_off
                 );
               ]))

let decl_hover_json ~cache ~roots ~documents ~target text decl (start, stop) =
  let decl =
    match
      Driver_lsp_types.enrich_decls ~cache ~roots ~documents ~target [ decl ]
    with
    | enriched :: _ -> enriched
    | [] -> decl
  in
  let members =
    match decl.dkind with
    | KModule -> (
        let names =
          (match decl.dimport with
            | Some literal ->
                Driver_lsp_resolve.members_of_literal ~roots ~documents
                  ~uri:decl.duri target literal
            | None ->
                Driver_lsp_resolve.module_members ~roots ~documents
                  ~uri:decl.duri target text decl.dname)
          |> List.map (fun member -> member.dname)
          |> List.sort_uniq String.compare
        in
        match names with
        | [] -> ""
        | _ -> (
            let shown, rest =
              let rec take n = function
                | [] -> ([], [])
                | x :: xs ->
                    if n <= 0 then ([], x :: xs)
                    else
                      let shown, rest = take (n - 1) xs in
                      (x :: shown, rest)
              in
              take 12 names
            in
            "\n\n" ^ String.concat ", " shown
            ^
            match rest with
            | [] -> ""
            | _ -> ", ... (" ^ string_of_int (List.length rest) ^ " more)"))
    | _ -> ""
  in
  let module_doc_part =
    match (decl.dkind, decl.dimport) with
    | KModule, Some literal -> (
        match
          Driver_lsp_resolve.module_text ~roots ~documents ~uri:decl.duri
            literal
        with
        | Some (_, dep_text) -> (
            match module_doc target dep_text with
            | "" -> ""
            | doc -> "\n\n" ^ doc)
        | None -> "")
    | _ -> ""
  in
  let must_consume_note =
    match (decl.dmust_consume, decl.dfinisher_for) with
    | [], None -> ""
    | (_ :: _ as finishers), _ ->
        "\n\nMust-consume: finish each value exactly once using "
        ^ String.concat ", " (List.map (fun name -> "`" ^ name ^ "`") finishers)
        ^ "."
    | _, Some type_name ->
        "\n\nFinishes a must-consume `" ^ type_name ^ "` value."
  in
  let value =
    "```va\n"
    ^ (if decl.dhover <> "" then decl.dhover else decl.ddetail)
    ^ "\n```" ^ must_consume_note ^ alias_note decl ^ module_doc_part ^ members
    ^ if decl.ddoc = "" then "" else "\n\n" ^ decl.ddoc
  in
  JObj
    [
      ("contents", JObj [ ("kind", JStr "markdown"); ("value", JStr value) ]);
      ("range", Driver_lsp_pos.range_json text start stop);
    ]

let hover ~cache ~roots ~documents ~target ~uri text offset =
  match member_hover ~cache ~roots ~documents ~target ~uri text offset with
  | Some json -> json
  | None -> (
      match import_literal_at target text offset with
      | Some (literal, span) -> (
          (* Hovering the import string shows the module it names,
             alias identification included, same as the binding. *)
          match
            declarations ~uri target text
            |> List.find_opt (fun d -> d.dimport = Some literal)
          with
          | Some decl ->
              decl_hover_json ~cache ~roots ~documents ~target text decl span
          | None -> JNull)
      | None -> (
          match Driver_lsp_intrinsics.at text offset with
          | Some (intrinsic, start, stop) ->
              Driver_lsp_intrinsics.hover_json text intrinsic start stop
          | None -> (
              (* The panic family has no declaration to resolve to.
             A user declaration with the same name shadows it, so
             the catalogue only answers when resolution found
             nothing. *)
              let builtin_hover () =
                match Driver_lsp_builtins.at target text offset with
                | Some (builtin, start, stop) ->
                    Driver_lsp_builtins.hover_json text builtin start stop
                | None -> JNull
              in
              match
                Driver_lsp_refs.target_at ~roots ~documents ~target uri text
                  offset
              with
              | Some info -> (
                  match info.Driver_lsp_refs.decl with
                  | Some decl ->
                      decl_hover_json ~cache ~roots ~documents ~target text decl
                        info.Driver_lsp_refs.word_span
                  | None -> builtin_hover ())
              | None -> builtin_hover ())))

let definition ~roots ~documents ~target ~uri text offset =
  (* Intrinsics and the panic family have no source declaration.
     Null is deliberate: hover carries the signature, and a fake
     location would send the user somewhere meaningless. A user
     declaration shadowing a builtin name still resolves below,
     because the guard only fires when resolution would find no
     declaration of its own; the catalogue check runs after. *)
  match import_literal_at target text offset with
  | Some (literal, _) -> (
      (* The import string names the module itself. *)
      match module_text ~roots ~documents ~uri literal with
      | Some (dep_uri, dep_text) -> location_json dep_uri dep_text 0 0
      | None -> JNull)
  | None -> (
      if Driver_lsp_intrinsics.at text offset <> None then JNull
      else
        match
          Driver_lsp_refs.target_at ~roots ~documents ~target uri text offset
        with
        | Some { decl = Some decl; _ } -> (
            match definition_location ~documents decl with
            | Some location -> location
            | None -> JNull)
        | _ -> JNull)

let type_definition ~roots ~documents ~target ~uri text offset =
  match Driver_lsp_refs.target_at ~roots ~documents ~target uri text offset with
  | Some { decl = Some decl; _ } -> (
      match type_decl_of ~roots ~documents ~uri target text decl with
      | Some type_decl -> (
          match decl_location ~documents type_decl with
          | Some location -> location
          | None -> JNull)
      | None -> JNull)
  | _ -> JNull
