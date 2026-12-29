open Driver_lsp_json
open Driver_lsp_decls
module A = Va_syntax.Ast

let contains (span : Va_base.Span.t) offset =
  span.start_off <= offset && offset <= span.end_off

let line_prefix text offset =
  let line_start, _ = Driver_lsp_pos.line_bounds text offset in
  String.sub text line_start (offset - line_start)

(* Every switch expression in the file, innermost last. *)
let switches target text =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let acc = ref [] in
  let rec expr (e : A.expr) =
    match e.edesc with
    | A.Expr_literal _ | A.Expr_null | A.Expr_name _ | A.Expr_dot_shorthand _
    | A.Expr_type _ | A.Expr_unreachable | A.Expr_invalid ->
        ()
    | A.Expr_unary (_, inner)
    | A.Expr_propagate inner
    | A.Expr_unwrap_optional inner
    | A.Expr_field (inner, _)
    | A.Expr_tuple_index (inner, _) ->
        expr inner
    | A.Expr_binary (_, a, b) | A.Expr_index (a, b) ->
        expr a;
        expr b
    | A.Expr_range (a, b, _) ->
        Option.iter expr a;
        Option.iter expr b
    | A.Expr_slice (a, lo, hi, _) ->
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
        acc := (e.espan, scrutinee, arms) :: !acc;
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
    | A.Item_fn f -> Option.iter block_ f.fbody
    | A.Item_binding b -> Option.iter expr b.binit
    | A.Item_test t -> block_ t.test_body
    | A.Item_comptime (_, e) -> expr e
    | A.Item_struct _ | A.Item_enum _ | A.Item_type_alias _ | A.Item_invalid ->
        ()
  in
  List.iter item_ file.fitems;
  !acc

let case_items ~roots ~documents ~uri target text offset =
  let prefix = String.trim (line_prefix text offset) in
  let after_case =
    prefix = "case"
    || String.starts_with ~prefix:"case " prefix
    || String.starts_with ~prefix:"case\t" prefix
  in
  let enclosing =
    switches target text
    |> List.filter (fun (span, _, arms) ->
        contains span offset
        && (after_case
           || not
                (List.exists
                   (fun (arm : A.arm) -> contains arm.arm_body.bspan offset)
                   arms)))
    |> List.sort (fun (a, _, _) (b, _, _) ->
        compare (a.Va_base.Span.end_off - a.start_off) (b.end_off - b.start_off))
    |> function
    | first :: _ -> Some first
    | [] -> None
  in
  match enclosing with
  | None -> None
  | Some (_, scrutinee, arms) -> (
      if not (after_case || prefix = "") then None
      else
        let enums =
          Driver_lsp_infer.scrutinee_enums ~roots ~documents ~uri target text
            scrutinee
        in
        match enums with
        | [] -> None
        | _ ->
            let covered =
              arms
              |> List.filter_map (fun (arm : A.arm) ->
                  match arm.arm_pat with
                  | Some { A.pat_desc = A.Pat_path ids; _ } ->
                      Some
                        (List.map (fun (id : A.ident) -> id.name) ids
                        |> List.rev |> List.hd)
                  | _ -> None)
            in
            let has_else =
              List.exists (fun (arm : A.arm) -> arm.arm_pat = None) arms
            in
            (* A shorthand dot already typed ([case .Gre]) is
               replaced, since VA patterns need the qualified form. *)
            let replace_start =
              let word_start =
                match Driver_lsp_pos.word_at text offset with
                | Some (_, start, _) -> start
                | None -> offset
              in
              if word_start > 0 && text.[word_start - 1] = '.' then
                word_start - 1
              else word_start
            in
            let word_end =
              match Driver_lsp_pos.word_at text offset with
              | Some (_, _, stop) -> stop
              | None -> offset
            in
            let text_edit insert =
              JObj
                [
                  ( "range",
                    Driver_lsp_pos.range_json text replace_start word_end );
                  ("newText", JStr insert);
                ]
            in
            let variant_items =
              enums
              |> List.concat_map (fun enum ->
                  enum.dchildren
                  |> List.filter (fun variant ->
                      variant.dkind = KVariant
                      && not (List.mem variant.dname covered))
                  |> List.map (fun variant ->
                      let qualified = enum.dname ^ "." ^ variant.dname in
                      let payload =
                        List.map (fun field -> field.dname) variant.dchildren
                      in
                      let pattern =
                        match payload with
                        | [] -> qualified ^ " {\n\t$0\n}"
                        | names ->
                            qualified ^ " => |" ^ String.concat ", " names
                            ^ "| {\n\t$0\n}"
                      in
                      let insert =
                        if after_case then pattern else "case " ^ pattern
                      in
                      Driver_lsp_item.decl_item variant
                        ~label:("case " ^ qualified) ~insert ~snippet:true
                        ~filter:qualified ~text_edit:(text_edit insert)))
            in
            let else_items =
              if has_else || after_case then []
              else
                let insert = "else {\n\t$0\n}" in
                [
                  Driver_lsp_item.item ~label:"else" ~kind:14
                    ~detail:"catch-all arm" ~insert ~snippet:true
                    ~text_edit:(text_edit insert) ();
                ]
            in
            Some (variant_items @ else_items))

type field_context =
  | Call_args of A.expr * A.arg list
  | Record_fields of string list option * (A.ident * A.expr) list
  | Pattern_fields of string list * (A.ident * A.pattern option) list

let field_contexts target text =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let acc = ref [] in
  let rec pattern (pat : A.pattern) =
    match pat.pat_desc with
    | A.Pat_record (ids, fields) ->
        acc :=
          ( pat.pat_span,
            Pattern_fields (List.map (fun (id : A.ident) -> id.name) ids, fields)
          )
          :: !acc;
        List.iter (fun (_, sub) -> Option.iter pattern sub) fields
    | A.Pat_tuple pats -> List.iter pattern pats
    | A.Pat_wildcard | A.Pat_name _ | A.Pat_literal _ | A.Pat_range _
    | A.Pat_path _ | A.Pat_type _ | A.Pat_invalid ->
        ()
  in
  let rec expr (e : A.expr) =
    match e.edesc with
    | A.Expr_literal _ | A.Expr_null | A.Expr_name _ | A.Expr_dot_shorthand _
    | A.Expr_type _ | A.Expr_unreachable | A.Expr_invalid ->
        ()
    | A.Expr_unary (_, inner)
    | A.Expr_propagate inner
    | A.Expr_unwrap_optional inner
    | A.Expr_field (inner, _)
    | A.Expr_tuple_index (inner, _) ->
        expr inner
    | A.Expr_binary (_, a, b) | A.Expr_index (a, b) ->
        expr a;
        expr b
    | A.Expr_range (a, b, _) ->
        Option.iter expr a;
        Option.iter expr b
    | A.Expr_slice (a, lo, hi, _) ->
        expr a;
        Option.iter expr lo;
        Option.iter expr hi
    | A.Expr_call (callee, args) ->
        acc := (e.espan, Call_args (callee, args)) :: !acc;
        expr callee;
        List.iter (fun (arg : A.arg) -> expr arg.arg_expr) args
    | A.Expr_list elems | A.Expr_vec (_, elems) -> List.iter expr elems
    | A.Expr_record (ids, fields) ->
        acc :=
          ( e.espan,
            Record_fields
              (Option.map (List.map (fun (id : A.ident) -> id.name)) ids, fields)
          )
          :: !acc;
        List.iter (fun (_, v) -> expr v) fields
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
            Option.iter pattern arm.arm_pat;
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
    | A.Stmt_assign (target, _, value) ->
        (match target with
        | A.Target_pattern pat -> pattern pat
        | A.Target_expr _ -> ());
        expr value
    | A.Stmt_return e | A.Stmt_break (_, e) -> Option.iter expr e
    | A.Stmt_continue _ | A.Stmt_invalid -> ()
    | A.Stmt_for (_, pat, iterable, body) ->
        pattern pat;
        expr iterable;
        block_ body
  and item_ (item : A.item) =
    match item.idesc with
    | A.Item_fn f -> Option.iter block_ f.fbody
    | A.Item_binding b ->
        pattern b.bpattern;
        Option.iter expr b.binit
    | A.Item_test t -> block_ t.test_body
    | A.Item_comptime (_, e) -> expr e
    | A.Item_struct _ | A.Item_enum _ | A.Item_type_alias _ | A.Item_invalid ->
        ()
  in
  List.iter item_ file.fitems;
  !acc

let param_name param =
  match String.index_opt param ':' with
  | Some colon -> String.trim (String.sub param 0 colon)
  | None -> param

let field_item name detail =
  Driver_lsp_item.item ~label:name ~kind:5 ~detail ~insert:(name ^ ": $0")
    ~snippet:true ~sort:("a" ^ name) ()

let field_items ~roots ~documents ~uri target text offset =
  (* Only at the start of an argument or field: the previous
     non-space character opens the list or separates entries. After a
     colon or an operator the user is writing a value, and the
     general list owns completion there. *)
  let partial_start =
    match Driver_lsp_pos.word_at text offset with
    | Some (_, start, _) -> start
    | None -> offset
  in
  let rec prev i =
    if i < 0 then None
    else if text.[i] = ' ' || text.[i] = '\t' || text.[i] = '\n' then
      prev (i - 1)
    else Some text.[i]
  in
  match prev (partial_start - 1) with
  | Some ('(' | ',' | '{') -> (
      let enclosing =
        field_contexts target text
        |> List.filter (fun (span, _) -> contains span offset)
        |> List.sort (fun (a, _) (b, _) ->
            compare
              (a.Va_base.Span.end_off - a.start_off)
              (b.end_off - b.start_off))
        |> function
        | first :: _ -> Some (snd first)
        | [] -> None
      in
      match enclosing with
      | None -> []
      | Some (Call_args (callee, args)) -> (
          let used =
            List.filter_map
              (fun (arg : A.arg) ->
                Option.map (fun (id : A.ident) -> id.name) arg.arg_name)
              args
          in
          (* The partial word being typed is not a used name yet. *)
          let used =
            List.filter
              (fun name ->
                not
                  (List.exists
                     (fun (arg : A.arg) ->
                       match arg.arg_name with
                       | Some id -> id.name = name && contains id.nspan offset
                       | None -> false)
                     args))
              used
          in
          match chain_of_expr callee with
          | None -> []
          | Some chain -> (
              match
                Driver_lsp_resolve.resolve_chain ~roots ~at:offset ~documents
                  ~uri target text chain
              with
              | Some decl when decl.dkind = KVariant ->
                  decl.dchildren
                  |> List.filter (fun field -> not (List.mem field.dname used))
                  |> List.map (fun field ->
                      field_item field.dname field.ddetail)
              | Some decl ->
                  decl.dparams
                  |> List.filter (fun param ->
                      param_name param <> "self"
                      && (not (String.ends_with ~suffix:": type" param))
                      && param <> "..."
                      && not (List.mem (param_name param) used))
                  |> List.map (fun param -> field_item (param_name param) param)
              | None -> []))
      | Some (Record_fields (path, fields)) -> (
          let used =
            List.map (fun ((id : A.ident), _) -> id.name) fields
            |> List.filter (fun name ->
                not
                  (List.exists
                     (fun ((id : A.ident), _) ->
                       id.name = name && contains id.nspan offset)
                     fields))
          in
          match path with
          | None -> []
          | Some path -> (
              match
                Driver_lsp_resolve.resolve_type_path ~roots ~documents ~uri
                  target text path
              with
              | Some type_decl ->
                  Driver_lsp_resolve.members_of_type ~roots ~documents ~uri
                    target text type_decl
                  |> List.filter (fun member ->
                      member.dkind = KField
                      && (not (List.mem member.dname used))
                      && (member.duri = uri || member.dpub))
                  |> List.map (fun member ->
                      field_item member.dname member.ddetail)
              | None -> []))
      | Some (Pattern_fields (path, fields)) -> (
          let used =
            List.map (fun ((id : A.ident), _) -> id.name) fields
            |> List.filter (fun name ->
                not
                  (List.exists
                     (fun ((id : A.ident), _) ->
                       id.name = name && contains id.nspan offset)
                     fields))
          in
          match
            Driver_lsp_resolve.resolve_type_path ~roots ~documents ~uri target
              text path
          with
          | Some type_decl ->
              Driver_lsp_resolve.members_of_type ~roots ~documents ~uri target
                text type_decl
              |> List.filter (fun member ->
                  member.dkind = KField
                  && (not (List.mem member.dname used))
                  && (member.duri = uri || member.dpub))
              |> List.map (fun member -> field_item member.dname member.ddetail)
          | None -> []))
  | _ -> []

let in_type_position target text offset =
  let prefix = line_prefix text offset in
  let trimmed = String.trim prefix in
  let word_prefix word =
    String.starts_with ~prefix:(word ^ " ") trimmed
    || String.starts_with ~prefix:(word ^ "\t") trimmed
  in
  let binding_annotation =
    (word_prefix "const" || word_prefix "var"
    || String.starts_with ~prefix:"pub const " trimmed
    || String.starts_with ~prefix:"pub var " trimmed)
    && String.contains prefix ':'
    && not (String.contains prefix '=')
  in
  let fn_signature =
    (word_prefix "fn" || String.starts_with ~prefix:"pub fn " trimmed)
    && String.contains prefix ':'
    && not (String.contains prefix '{')
  in
  let struct_field =
    let file, _ = Va_syntax.Parser.parse_file_recover target text in
    List.exists
      (fun (item : A.item) ->
        match item.idesc with
        | A.Item_struct _ ->
            contains item.ispan offset && String.contains prefix ':'
        | _ -> false)
      file.fitems
  in
  binding_annotation || fn_signature || struct_field
