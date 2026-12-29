open Va_base
open Driver_lsp_json
open Driver_lsp_decls
open Driver_lsp_resolve
module A = Va_syntax.Ast

(* See driver_lsp_calls.mli. Item [data] names the declaration by
   file, name span, and name, so it re-resolves against current text. *)

let contains haystack needle =
  let n = String.length haystack and m = String.length needle in
  let rec go i =
    i + m <= n && (String.sub haystack i m = needle || go (i + 1))
  in
  m > 0 && go 0

let is_callable (decl : decl) =
  match decl.dkind with
  | KFn | KVariant | KTest -> true
  | KConst | KVar -> decl.dparams <> []
  | KParam -> contains decl.ddetail "fn("
  | KStruct | KEnum | KType | KField | KModule -> false

let kind_number (decl : decl) =
  match decl.dkind with
  | KFn -> if decl.dself <> None then 6 (* Method *) else 12 (* Function *)
  | KVariant -> 22 (* EnumMember *)
  | KTest | KParam -> 12
  | KConst | KVar -> if decl.dparams <> [] then 12 else 13 (* Variable *)
  | KStruct | KEnum | KType | KField | KModule -> 12

let detail_of (decl : decl) =
  match decl.dkind with
  | (KConst | KVar) when decl.dparams <> [] -> (
      "fn " ^ decl.dname ^ "("
      ^ String.concat ", " decl.dparams
      ^ ")"
      ^
      match decl.dty with
      | Some path -> ": " ^ String.concat "." path
      | None -> "")
  | _ -> decl.ddetail

let item_json ~documents (decl : decl) =
  match text_of_uri ~documents decl.duri with
  | None -> None
  | Some text ->
      Some
        (JObj
           [
             ("name", JStr decl.dname);
             ("kind", JNum (float_of_int (kind_number decl)));
             ("detail", JStr (detail_of decl));
             ("uri", JStr decl.duri);
             ( "range",
               Driver_lsp_pos.range_json text decl.dfull.Span.start_off
                 decl.dfull.end_off );
             ( "selectionRange",
               Driver_lsp_pos.range_json text decl.dspan.Span.start_off
                 decl.dspan.end_off );
             ( "data",
               JObj
                 [
                   ("uri", JStr decl.duri);
                   ("name", JStr decl.dname);
                   ("start", JNum (float_of_int decl.dspan.Span.start_off));
                 ] );
           ])

let rec with_children decls =
  List.concat_map (fun d -> d :: with_children d.dchildren) decls

let decls_in_file ~uri target text =
  with_children (declarations ~uri target text) @ locals ~uri target text

let find_decl ~documents ~target uri name start =
  match text_of_uri ~documents uri with
  | None -> None
  | Some text ->
      decls_in_file ~uri target text
      |> List.find_opt (fun d ->
          d.dname = name && d.dspan.Span.start_off = start)

let prepare ~roots ~documents ~target uri text offset =
  if Driver_lsp_intrinsics.at text offset <> None then JNull
  else
    match
      Driver_lsp_refs.target_at ~roots ~documents ~target uri text offset
    with
    | Some { decl = Some decl; _ }
      when is_callable decl && decl.dspan <> Span.dummy && not decl.dsynthetic
      -> (
        match item_json ~documents decl with
        | Some item -> JArr [ item ]
        | None -> JNull)
    | _ -> JNull

(* Callable regions of one file: (span, declaration) for every
   function, test, closure binding, and top-level binding initializer.
   An anonymous closure is a region with no declaration, so a call
   inside it falls through to the enclosing named callable. *)
let regions ~uri target text =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let all = decls_in_file ~uri target text in
  let decl_at (id : A.ident) =
    List.find_opt
      (fun d ->
        d.dname = id.name && d.dspan.Span.start_off = id.nspan.Span.start_off)
      all
  in
  let acc = ref [] in
  let add span decl = acc := (span, decl) :: !acc in
  let rec walk_expr (e : A.expr) =
    match e.edesc with
    | A.Expr_literal _ | A.Expr_null | A.Expr_name _ | A.Expr_dot_shorthand _
    | A.Expr_type _ | A.Expr_unreachable | A.Expr_invalid ->
        ()
    | A.Expr_unary (_, inner)
    | A.Expr_propagate inner
    | A.Expr_unwrap_optional inner
    | A.Expr_field (inner, _)
    | A.Expr_tuple_index (inner, _) ->
        walk_expr inner
    | A.Expr_binary (_, a, b) | A.Expr_index (a, b) ->
        walk_expr a;
        walk_expr b
    | A.Expr_range (a, b, _) ->
        Option.iter walk_expr a;
        Option.iter walk_expr b
    | A.Expr_call (callee, args) ->
        walk_expr callee;
        List.iter (fun (a : A.arg) -> walk_expr a.arg_expr) args
    | A.Expr_slice (a, lo, hi, _) ->
        walk_expr a;
        Option.iter walk_expr lo;
        Option.iter walk_expr hi
    | A.Expr_list elems | A.Expr_vec (_, elems) -> List.iter walk_expr elems
    | A.Expr_record (_, fields) -> List.iter (fun (_, v) -> walk_expr v) fields
    | A.Expr_block block | A.Expr_unsafe block | A.Expr_comptime block ->
        walk_block block
    | A.Expr_if if_ -> (
        walk_expr if_.if_cond;
        walk_block if_.if_then;
        match if_.if_else with
        | None -> ()
        | Some (A.Else_block block) -> walk_block block
        | Some (A.Else_if inner) -> walk_expr inner)
    | A.Expr_switch (scrutinee, arms) ->
        walk_expr scrutinee;
        List.iter
          (fun (arm : A.arm) ->
            Option.iter walk_expr arm.arm_guard;
            walk_block arm.arm_body)
          arms
    | A.Expr_while (_, cond, _, body) ->
        walk_expr cond;
        walk_block body
    | A.Expr_closure (_, body) ->
        add e.espan None;
        walk_block body
    | A.Expr_intrinsic (_, args) -> List.iter walk_expr args
    | A.Expr_asm (_, operands) -> List.iter (fun (v, _) -> walk_expr v) operands
  and walk_block (block : A.block) = List.iter walk_stmt block.bstmts
  and walk_stmt (stmt : A.stmt) =
    match stmt.sdesc with
    | A.Stmt_decl item -> walk_item item
    | A.Stmt_expr e | A.Stmt_defer e | A.Stmt_errdefer e -> walk_expr e
    | A.Stmt_assign (target_, _, e) ->
        (match target_ with
        | A.Target_expr place -> walk_expr place
        | A.Target_pattern _ -> ());
        walk_expr e
    | A.Stmt_return e | A.Stmt_break (_, e) -> Option.iter walk_expr e
    | A.Stmt_continue _ | A.Stmt_invalid -> ()
    | A.Stmt_for (_, _, iterable, body) ->
        walk_expr iterable;
        walk_block body
  and walk_binding ~full (b : A.binding) =
    match b.binit with
    | Some ({ A.edesc = A.Expr_closure (_, body); _ } as init) -> (
        match pattern_names b.bpattern with
        | [ id ] ->
            add init.espan (decl_at id);
            walk_block body
        | _ -> walk_expr init)
    | Some init ->
        (match pattern_names b.bpattern with
        | [ id ] -> add full (decl_at id)
        | _ -> ());
        walk_expr init
    | None -> ()
  and walk_item (item : A.item) =
    match item.idesc with
    | A.Item_fn f ->
        let decl =
          match decl_at f.fname with
          | Some _ as found -> found
          | None ->
              (* A nested function has no top-level declaration record;
                 build the same shape declarations builds. *)
              let params = List.map render_param f.fsig.params in
              Some
                (make ~uri ~kind:KFn ~name:f.fname.name ~span:f.fname.nspan
                   ~full:item.ispan
                   ~detail:
                     (Printf.sprintf "fn %s(%s)%s" f.fname.name
                        (String.concat ", " params)
                        (match f.fsig.ret with
                        | Some t -> ": " ^ render_ty t
                        | None -> ""))
                   ~params ())
        in
        add item.ispan decl;
        Option.iter walk_block f.fbody
    | A.Item_test t ->
        let name =
          let raw = t.test_name.ltext in
          let n = String.length raw in
          if n >= 2 && raw.[0] = '"' then String.sub raw 1 (n - 2) else raw
        in
        add item.ispan
          (List.find_opt
             (fun d ->
               d.dname = name
               && d.dspan.Span.start_off = t.test_name.lspan.Span.start_off)
             all);
        walk_block t.test_body
    | A.Item_binding b -> walk_binding ~full:item.ispan b
    | A.Item_comptime (_, e) -> walk_expr e
    | A.Item_struct _ | A.Item_enum _ | A.Item_type_alias _ | A.Item_invalid ->
        ()
  in
  List.iter walk_item file.fitems;
  !acc

let enclosing_caller ~uri target text offset =
  regions ~uri target text
  |> List.filter (fun (span, decl) ->
      decl <> None
      && span.Span.start_off <= offset
      && offset < span.Span.end_off)
  |> List.sort (fun (a, _) (b, _) ->
      compare
        (a.Span.end_off - a.Span.start_off)
        (b.Span.end_off - b.Span.start_off))
  |> function
  | (_, Some decl) :: _ -> Some decl
  | _ -> None

let decl_of_item ~documents ~target params =
  let item = Option.value (field "item" params) ~default:JNull in
  let data = Option.value (field "data" item) ~default:JNull in
  match
    ( Option.bind (field "uri" data) as_string,
      Option.bind (field "name" data) as_string,
      Option.bind (field "start" data) as_int )
  with
  | Some uri, Some name, Some start -> (
      match find_decl ~documents ~target uri name start with
      | Some _ as found -> found
      | None ->
          (* A nested function is a caller item but not a top-level or
             local declaration, so look among the callable regions. *)
          Option.bind (text_of_uri ~documents uri) (fun text ->
              regions ~uri target text
              |> List.find_map (fun (_, decl) ->
                  match decl with
                  | Some d when d.dname = name && d.dspan.Span.start_off = start
                    ->
                      Some d
                  | _ -> None)))
  | _ -> None

let followed_by_paren text stop =
  let rec go i =
    if i >= String.length text then false
    else
      match text.[i] with
      | ' ' | '\t' | '\n' | '\r' -> go (i + 1)
      | '(' -> true
      | _ -> false
  in
  go stop

let group_calls ~documents entries =
  (* entries: (decl, file uri, file text, from span) *)
  let grouped =
    List.fold_left
      (fun acc (decl, uri, text, span) ->
        let key = (decl.duri, decl.dspan.Span.start_off, decl.dname) in
        match List.assoc_opt key acc with
        | Some (d, ranges) ->
            (key, (d, (uri, text, span) :: ranges)) :: List.remove_assoc key acc
        | None -> (key, (decl, [ (uri, text, span) ])) :: acc)
      [] entries
  in
  grouped |> List.map snd
  |> List.sort (fun (a, _) (b, _) ->
      match compare a.dname b.dname with
      | 0 -> compare a.duri b.duri
      | order -> order)
  |> List.filter_map (fun (decl, ranges) ->
      match item_json ~documents decl with
      | None -> None
      | Some item ->
          Some
            (JObj
               [
                 ("from", item);
                 ( "fromRanges",
                   JArr
                     (ranges |> List.rev
                     |> List.map (fun (_, text, (start, stop)) ->
                         Driver_lsp_pos.range_json text start stop)) );
               ]))

let incoming ~roots ~documents ~target params =
  match decl_of_item ~documents ~target params with
  | None -> JArr []
  | Some decl ->
      let info : Driver_lsp_refs.target_info =
        {
          word = decl.dname;
          word_span = (decl.dspan.Span.start_off, decl.dspan.end_off);
          decl = Some decl;
          definition_only = false;
        }
      in
      let occurrences =
        Driver_lsp_refs.occurrences_of ~roots ~documents ~target decl.duri
          (Option.value (text_of_uri ~documents decl.duri) ~default:"")
          info
      in
      let entries =
        occurrences
        |> List.filter (fun occ ->
            let start, stop = occ.Driver_lsp_refs.ospan in
            (not
               (occ.Driver_lsp_refs.ouri = decl.duri
               && start = decl.dspan.Span.start_off))
            && followed_by_paren occ.Driver_lsp_refs.otext stop)
        |> List.filter_map (fun occ ->
            match
              enclosing_caller ~uri:occ.Driver_lsp_refs.ouri target
                occ.Driver_lsp_refs.otext
                (fst occ.Driver_lsp_refs.ospan)
            with
            | Some caller
              when is_callable caller || caller.dkind = KConst
                   || caller.dkind = KVar ->
                Some
                  ( caller,
                    occ.Driver_lsp_refs.ouri,
                    occ.Driver_lsp_refs.otext,
                    occ.Driver_lsp_refs.ospan )
            | _ -> None)
      in
      JArr (group_calls ~documents entries)

(* The body block of the declaration, when it has one in source. *)
let body_of ~uri target text (decl : decl) =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let found = ref None in
  let matches (id : A.ident) =
    id.name = decl.dname && id.nspan.Span.start_off = decl.dspan.Span.start_off
  in
  let rec walk_expr (e : A.expr) =
    match e.edesc with
    | A.Expr_closure (_, body) -> walk_block body
    | A.Expr_block block | A.Expr_unsafe block | A.Expr_comptime block ->
        walk_block block
    | A.Expr_if if_ -> (
        walk_expr if_.if_cond;
        walk_block if_.if_then;
        match if_.if_else with
        | None -> ()
        | Some (A.Else_block block) -> walk_block block
        | Some (A.Else_if inner) -> walk_expr inner)
    | A.Expr_switch (scrutinee, arms) ->
        walk_expr scrutinee;
        List.iter
          (fun (arm : A.arm) ->
            Option.iter walk_expr arm.arm_guard;
            walk_block arm.arm_body)
          arms
    | A.Expr_while (_, cond, _, body) ->
        walk_expr cond;
        walk_block body
    | A.Expr_call (callee, args) ->
        walk_expr callee;
        List.iter (fun (a : A.arg) -> walk_expr a.arg_expr) args
    | A.Expr_binary (_, a, b) | A.Expr_index (a, b) ->
        walk_expr a;
        walk_expr b
    | A.Expr_unary (_, inner)
    | A.Expr_propagate inner
    | A.Expr_unwrap_optional inner
    | A.Expr_field (inner, _)
    | A.Expr_tuple_index (inner, _) ->
        walk_expr inner
    | A.Expr_range (a, b, _) ->
        Option.iter walk_expr a;
        Option.iter walk_expr b
    | A.Expr_slice (a, lo, hi, _) ->
        walk_expr a;
        Option.iter walk_expr lo;
        Option.iter walk_expr hi
    | A.Expr_list elems | A.Expr_vec (_, elems) -> List.iter walk_expr elems
    | A.Expr_record (_, fields) -> List.iter (fun (_, v) -> walk_expr v) fields
    | A.Expr_intrinsic (_, args) -> List.iter walk_expr args
    | A.Expr_asm (_, operands) -> List.iter (fun (v, _) -> walk_expr v) operands
    | A.Expr_literal _ | A.Expr_null | A.Expr_name _ | A.Expr_dot_shorthand _
    | A.Expr_type _ | A.Expr_unreachable | A.Expr_invalid ->
        ()
  and walk_block (block : A.block) = List.iter walk_stmt block.bstmts
  and walk_stmt (stmt : A.stmt) =
    match stmt.sdesc with
    | A.Stmt_decl item -> walk_item item
    | A.Stmt_expr e | A.Stmt_defer e | A.Stmt_errdefer e -> walk_expr e
    | A.Stmt_assign (_, _, e) -> walk_expr e
    | A.Stmt_return e | A.Stmt_break (_, e) -> Option.iter walk_expr e
    | A.Stmt_continue _ | A.Stmt_invalid -> ()
    | A.Stmt_for (_, _, iterable, body) ->
        walk_expr iterable;
        walk_block body
  and walk_item (item : A.item) =
    match item.idesc with
    | A.Item_fn f ->
        if matches f.fname then found := f.fbody
        else Option.iter walk_block f.fbody
    | A.Item_test t ->
        if t.test_name.lspan.Span.start_off = decl.dspan.Span.start_off then
          found := Some t.test_body
        else walk_block t.test_body
    | A.Item_binding b -> (
        match b.binit with
        | Some { A.edesc = A.Expr_closure (_, body); _ }
          when List.exists matches (pattern_names b.bpattern) ->
            found := Some body
        | Some init -> walk_expr init
        | None -> ())
    | A.Item_comptime (_, e) -> walk_expr e
    | A.Item_struct _ | A.Item_enum _ | A.Item_type_alias _ | A.Item_invalid ->
        ()
  in
  ignore uri;
  List.iter walk_item file.fitems;
  !found

let outgoing ~roots ~documents ~target params =
  match decl_of_item ~documents ~target params with
  | None -> JArr []
  | Some decl -> (
      match text_of_uri ~documents decl.duri with
      | None -> JArr []
      | Some text -> (
          match body_of ~uri:decl.duri target text decl with
          | None -> JArr []
          | Some body ->
              let entries = ref [] in
              let record callee span =
                if
                  is_callable callee && callee.dspan <> Span.dummy
                  && not callee.dsynthetic
                then entries := (callee, decl.duri, text, span) :: !entries
              in
              let resolve_name (id : A.ident) =
                match
                  Driver_lsp_refs.target_at ~roots ~documents ~target decl.duri
                    text id.nspan.Span.start_off
                with
                | Some { decl = Some callee; _ } -> Some callee
                | _ -> None
              in
              let rec walk_expr (e : A.expr) =
                match e.edesc with
                | A.Expr_call (callee, args) ->
                    (match callee.edesc with
                    | A.Expr_name ids -> (
                        match List.rev ids with
                        | last :: _ ->
                            Option.iter
                              (fun d ->
                                record d
                                  (last.nspan.Span.start_off, last.nspan.end_off))
                              (resolve_name last)
                        | [] -> ())
                    | A.Expr_field (inner, id) ->
                        walk_expr inner;
                        Option.iter
                          (fun d ->
                            record d (id.nspan.Span.start_off, id.nspan.end_off))
                          (resolve_name id)
                    | A.Expr_dot_shorthand id ->
                        Option.iter
                          (fun d ->
                            record d (id.nspan.Span.start_off, id.nspan.end_off))
                          (Driver_lsp_at.shorthand_variant ~roots ~documents
                             ~uri:decl.duri target text ~expected:None id.name)
                    | _ -> walk_expr callee);
                    List.iter (fun (a : A.arg) -> walk_expr a.arg_expr) args
                | A.Expr_closure _ ->
                    (* A nested closure's calls are its own, reached by
                       expanding that closure binding. *)
                    ()
                | A.Expr_literal _ | A.Expr_null | A.Expr_name _
                | A.Expr_dot_shorthand _ | A.Expr_type _ | A.Expr_unreachable
                | A.Expr_invalid ->
                    ()
                | A.Expr_unary (_, inner)
                | A.Expr_propagate inner
                | A.Expr_unwrap_optional inner
                | A.Expr_field (inner, _)
                | A.Expr_tuple_index (inner, _) ->
                    walk_expr inner
                | A.Expr_binary (_, a, b) | A.Expr_index (a, b) ->
                    walk_expr a;
                    walk_expr b
                | A.Expr_range (a, b, _) ->
                    Option.iter walk_expr a;
                    Option.iter walk_expr b
                | A.Expr_slice (a, lo, hi, _) ->
                    walk_expr a;
                    Option.iter walk_expr lo;
                    Option.iter walk_expr hi
                | A.Expr_list elems | A.Expr_vec (_, elems) ->
                    List.iter walk_expr elems
                | A.Expr_record (_, fields) ->
                    List.iter (fun (_, v) -> walk_expr v) fields
                | A.Expr_block block
                | A.Expr_unsafe block
                | A.Expr_comptime block ->
                    walk_block block
                | A.Expr_if if_ -> (
                    walk_expr if_.if_cond;
                    walk_block if_.if_then;
                    match if_.if_else with
                    | None -> ()
                    | Some (A.Else_block block) -> walk_block block
                    | Some (A.Else_if inner) -> walk_expr inner)
                | A.Expr_switch (scrutinee, arms) ->
                    walk_expr scrutinee;
                    List.iter
                      (fun (arm : A.arm) ->
                        Option.iter walk_expr arm.arm_guard;
                        walk_block arm.arm_body)
                      arms
                | A.Expr_while (_, cond, _, body) ->
                    walk_expr cond;
                    walk_block body
                | A.Expr_intrinsic (_, args) ->
                    (* Intrinsics have no declaration to point at. Their
                       arguments can still contain real calls. *)
                    List.iter walk_expr args
                | A.Expr_asm (_, operands) ->
                    List.iter (fun (v, _) -> walk_expr v) operands
              and walk_block (block : A.block) =
                List.iter walk_stmt block.bstmts
              and walk_stmt (stmt : A.stmt) =
                match stmt.sdesc with
                | A.Stmt_decl item -> (
                    match item.idesc with
                    | A.Item_binding b -> (
                        match b.binit with
                        | Some { A.edesc = A.Expr_closure _; _ } -> ()
                        | Some init -> walk_expr init
                        | None -> ())
                    | A.Item_fn _ | A.Item_test _ | A.Item_struct _
                    | A.Item_enum _ | A.Item_type_alias _ | A.Item_comptime _
                    | A.Item_invalid ->
                        ())
                | A.Stmt_expr e | A.Stmt_defer e | A.Stmt_errdefer e ->
                    walk_expr e
                | A.Stmt_assign (target_, _, e) ->
                    (match target_ with
                    | A.Target_expr place -> walk_expr place
                    | A.Target_pattern _ -> ());
                    walk_expr e
                | A.Stmt_return e | A.Stmt_break (_, e) ->
                    Option.iter walk_expr e
                | A.Stmt_continue _ | A.Stmt_invalid -> ()
                | A.Stmt_for (_, _, iterable, body) ->
                    walk_expr iterable;
                    walk_block body
              in
              walk_block body;
              (* group_calls builds [from]; outgoing wants [to]. *)
              let grouped = group_calls ~documents (List.rev !entries) in
              JArr
                (List.map
                   (function
                     | JObj fields ->
                         JObj
                           (List.map
                              (fun (k, v) ->
                                if k = "from" then ("to", v) else (k, v))
                              fields)
                     | other -> other)
                   grouped)))
