module A = Va_syntax.Ast
open Driver_lsp_decls
open Driver_lsp_resolve

(* Expected types are carried as written types ([Ast.ty]) while
   walking to the shorthand, so a list element, a record field, and a
   union member each narrow the expectation the way the compiler
   does. Only at the shorthand itself is the type turned into enum
   declarations. *)

let visible_enums ~roots ~documents ~uri target text =
  let own =
    declarations ~uri target text
    |> List.filter (fun decl -> decl.dkind = KEnum)
  in
  let imported =
    import_bindings target text
    |> List.concat_map (fun (_, literal, _) ->
        members_of_literal ~roots ~documents ~uri target literal
        |> List.filter (fun decl -> decl.dkind = KEnum))
  in
  own @ imported

let decl_document ~documents ~uri text decl =
  if decl.duri = uri then (uri, text)
  else
    match text_of_uri ~documents decl.duri with
    | Some decl_text -> (decl.duri, decl_text)
    | None -> (uri, text)

(* Enum declarations a written type can hold: the type itself when it
   is an enum, the members of a union (an error union's error enum
   among them), and through an optional. A slice or array names its
   element only in element position, which the walk handles, so it
   contributes nothing here. *)
let rec enums_of_ty ~roots ~documents ~uri target text (ty : A.ty) =
  match ty.tdesc with
  | A.Ty_name ids | A.Ty_applied (ids, _) -> (
      let path = List.map (fun (id : A.ident) -> id.name) ids in
      match resolve_type_path ~roots ~documents ~uri target text path with
      | Some decl when decl.dkind = KEnum -> [ decl ]
      | Some decl when decl.dkind = KType -> (
          (* An alias to an enum expects the enum's variants. *)
          match decl.dty with
          | Some aliased -> (
              let decl_uri, decl_text =
                decl_document ~documents ~uri text decl
              in
              match
                resolve_type_path ~roots ~documents ~uri:decl_uri target
                  decl_text aliased
              with
              | Some enum when enum.dkind = KEnum -> [ enum ]
              | _ -> [])
          | None -> [])
      | _ -> [])
  | A.Ty_union members ->
      List.concat_map (enums_of_ty ~roots ~documents ~uri target text) members
  | A.Ty_optional inner -> enums_of_ty ~roots ~documents ~uri target text inner
  | A.Ty_error | A.Ty_pointer _ | A.Ty_many_pointer _ | A.Ty_sentinel_pointer _
  | A.Ty_slice _ | A.Ty_array _ | A.Ty_tuple _ | A.Ty_literal _ | A.Ty_null
  | A.Ty_record _ | A.Ty_fn _ | A.Ty_invalid ->
      []

(* Type declarations a written type can hold for member shorthand:
   the struct, enum, or alias target itself, union members, and
   through an optional. *)
let rec types_of_ty ~roots ~documents ~uri target text (ty : A.ty) =
  match ty.tdesc with
  | A.Ty_name ids | A.Ty_applied (ids, _) -> (
      let path = List.map (fun (id : A.ident) -> id.name) ids in
      match resolve_type_path ~roots ~documents ~uri target text path with
      | Some decl when decl.dkind = KEnum || decl.dkind = KStruct -> [ decl ]
      | Some decl when decl.dkind = KType -> (
          match decl.dty with
          | Some aliased -> (
              let decl_uri, decl_text =
                decl_document ~documents ~uri text decl
              in
              match
                resolve_type_path ~roots ~documents ~uri:decl_uri target
                  decl_text aliased
              with
              | Some target_decl
                when target_decl.dkind = KEnum || target_decl.dkind = KStruct ->
                  [ target_decl ]
              | _ -> [ decl ])
          | None -> [ decl ])
      | _ -> [])
  | A.Ty_union members ->
      List.concat_map (types_of_ty ~roots ~documents ~uri target text) members
  | A.Ty_optional inner -> types_of_ty ~roots ~documents ~uri target text inner
  | A.Ty_error | A.Ty_pointer _ | A.Ty_many_pointer _ | A.Ty_sentinel_pointer _
  | A.Ty_slice _ | A.Ty_array _ | A.Ty_tuple _ | A.Ty_literal _ | A.Ty_null
  | A.Ty_record _ | A.Ty_fn _ | A.Ty_invalid ->
      []

let parse_ty target rendered =
  match Va_syntax.Parser.parse_type target rendered with
  | Ok ty -> Some ty
  | Error _ -> None

(* The written type in a rendered parameter or field:
   [c: Color] and [err: i32 | ParseError] parse back to the type the
   declaration wrote. A rest parameter's element type is what each
   trailing argument expects. *)
let param_ty target rendered =
  match String.index_opt rendered ':' with
  | None -> None
  | Some colon ->
      let rendered =
        String.trim
          (String.sub rendered (colon + 1) (String.length rendered - colon - 1))
      in
      if rendered = "type" then None else parse_ty target rendered

(* The type a value declaration was annotated with, or a function's
   return type, as a written type in its declaring document. *)
let decl_ty ~documents ~uri text decl =
  let decl_uri, decl_text = decl_document ~documents ~uri text decl in
  let rendered =
    match decl.dkind with
    | KFn -> (
        match String.rindex_opt decl.ddetail ')' with
        | Some close
          when close + 2 < String.length decl.ddetail
               && String.sub decl.ddetail (close + 1) 2 = ": " ->
            Some
              (String.sub decl.ddetail (close + 3)
                 (String.length decl.ddetail - close - 3))
        | _ -> None)
    | KVar | KConst | KParam | KField -> (
        match String.index_opt decl.ddetail ':' with
        | Some colon ->
            Some
              (String.trim
                 (String.sub decl.ddetail (colon + 1)
                    (String.length decl.ddetail - colon - 1)))
        | None -> None)
    | KStruct | KEnum | KType | KVariant | KModule | KTest -> None
  in
  (decl_uri, decl_text, rendered)

let rec enums_of_decl ~roots ~documents ~uri target text decl =
  let decl_uri, decl_text, rendered = decl_ty ~documents ~uri text decl in
  match rendered with
  | Some rendered -> (
      match parse_ty target rendered with
      | Some ty ->
          enums_of_ty ~roots ~documents ~uri:decl_uri target decl_text ty
      | None -> [])
  | None -> (
      (* An inferred binding from a call or a copy: the callee's
         return type or the copied value's type names the enum, as
         in [const result = parse()] with an error-union return. *)
      let from_init =
        match decl.dinit with
        | Some (Init_call chain) | Some (Init_name chain) -> (
            match
              resolve_chain ~roots ~documents ~uri:decl_uri target decl_text
                chain
            with
            | Some callee ->
                enums_of_decl ~roots ~documents ~uri:decl_uri target decl_text
                  callee
            | None -> [])
        | Some (Init_record _) | Some (Init_list _) | None -> []
      in
      match from_init with
      | [] -> (
          match type_decl_of ~roots ~documents ~uri target text decl with
          | Some type_decl when type_decl.dkind = KEnum -> [ type_decl ]
          | _ -> [])
      | enums -> enums)

let rec types_of_decl ~roots ~documents ~uri target text decl =
  let decl_uri, decl_text, rendered = decl_ty ~documents ~uri text decl in
  match rendered with
  | Some rendered -> (
      match parse_ty target rendered with
      | Some ty ->
          types_of_ty ~roots ~documents ~uri:decl_uri target decl_text ty
      | None -> [])
  | None -> (
      let from_init =
        match decl.dinit with
        | Some (Init_call chain) | Some (Init_name chain) -> (
            match
              resolve_chain ~roots ~documents ~uri:decl_uri target decl_text
                chain
            with
            | Some callee ->
                types_of_decl ~roots ~documents ~uri:decl_uri target decl_text
                  callee
            | None -> [])
        | Some (Init_record _) | Some (Init_list _) | None -> []
      in
      match from_init with
      | [] -> (
          match type_decl_of ~roots ~documents ~uri target text decl with
          | Some type_decl
            when type_decl.dkind = KEnum || type_decl.dkind = KStruct ->
              [ type_decl ]
          | _ -> [])
      | types -> types)

let contains (span : Va_base.Span.t) offset =
  span.start_off <= offset && offset <= span.end_off

(* Parameters a call argument can fill: the [self] receiver and type
   parameters are supplied by the receiver and the instantiation, not
   written at the call site. *)
let callable_params (decl : decl) =
  decl.dparams
  |> List.filter (fun param ->
      let name =
        match String.index_opt param ':' with
        | Some colon -> String.trim (String.sub param 0 colon)
        | None -> param
      in
      name <> "self"
      && (not (String.ends_with ~suffix:": type" param))
      && param <> "...")

let expected_at ~of_ty ~of_decl ~roots ~documents ~uri target text offset =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let enums_of expected =
    match expected with
    | Some ty -> of_ty ~roots ~documents ~uri target text ty
    | None -> []
  in
  (* The enum type of the other side of a comparison, when it names
     one: [c == .Green] expects [c]'s enum. *)
  let comparison_types (other : A.expr) =
    match chain_of_expr other with
    | Some chain -> (
        match
          resolve_chain ~roots ~at:offset ~documents ~uri target text chain
        with
        | Some decl when decl.dkind = KVariant -> (
            match decl.dparent with
            | Some parent ->
                of_ty ~roots ~documents ~uri target text
                  {
                    A.tdesc =
                      A.Ty_name
                        [ { A.name = parent; nspan = Va_base.Span.dummy } ];
                    tspan = Va_base.Span.dummy;
                  }
            | None -> [])
        | Some decl -> of_decl ~roots ~documents ~uri target text decl
        | None -> [])
    | None -> []
  in
  let rec expr ?(expected_decls = []) ~expected ~ret (e : A.expr) =
    if not (contains e.espan offset) then []
    else
      match e.edesc with
      | A.Expr_dot_shorthand _ -> enums_of expected @ expected_decls
      | A.Expr_literal _ | A.Expr_null | A.Expr_name _ | A.Expr_type _
      | A.Expr_unreachable | A.Expr_invalid ->
          []
      | A.Expr_call (callee, args) ->
          if contains callee.espan offset then
            (* A shorthand payload constructor: [.Circle(...)] expects
               the enum the whole call is expected to produce. *)
            expr ~expected_decls ~expected ~ret callee
          else
            let callee_decl =
              match chain_of_expr callee with
              | Some chain ->
                  resolve_chain ~roots ~at:offset ~documents ~uri target text
                    chain
              | None -> None
            in
            let params =
              match callee_decl with
              | Some decl when decl.dkind = KVariant ->
                  List.map (fun field -> field.ddetail) decl.dchildren
              | Some decl -> callable_params decl
              | None -> []
            in
            let callee_uri, callee_text =
              match callee_decl with
              | Some decl -> decl_document ~documents ~uri text decl
              | None -> (uri, text)
            in
            args
            |> List.mapi (fun index arg -> (index, (arg : A.arg)))
            |> List.concat_map (fun (index, (arg : A.arg)) ->
                let param =
                  match arg.arg_name with
                  | Some name ->
                      List.find_opt
                        (fun param ->
                          match String.index_opt param ':' with
                          | Some colon ->
                              String.trim (String.sub param 0 colon) = name.name
                          | None -> param = name.name)
                        params
                  | None -> List.nth_opt params index
                in
                let arg_expected = Option.bind param (param_ty target) in
                (* A parameter type written in the callee's module
                   names enums there, not in the caller's. *)
                match expr ~expected:arg_expected ~ret arg.arg_expr with
                | [] -> []
                | _ as found when callee_uri = uri -> found
                | _ -> (
                    (* Re-resolve the same written type in the
                       callee's document. *)
                    match arg_expected with
                    | Some ty ->
                        of_ty ~roots ~documents ~uri:callee_uri target
                          callee_text ty
                    | None -> []))
      | A.Expr_record (ids, fields) ->
          let type_decl =
            match ids with
            | Some ids ->
                resolve_type_path ~roots ~documents ~uri target text
                  (List.map (fun (id : A.ident) -> id.name) ids)
            | None -> (
                match expected with
                | Some { A.tdesc = A.Ty_name ids; _ }
                | Some { A.tdesc = A.Ty_applied (ids, _); _ } ->
                    resolve_type_path ~roots ~documents ~uri target text
                      (List.map (fun (id : A.ident) -> id.name) ids)
                | _ -> None)
          in
          fields
          |> List.concat_map (fun ((field : A.ident), value) ->
              let field_expected =
                match type_decl with
                | Some decl ->
                    members_of_type ~roots ~documents ~uri target text decl
                    |> List.find_opt (fun member ->
                        member.dkind = KField && member.dname = field.name)
                    |> fun found ->
                    Option.bind found (fun member ->
                        let _, _, rendered =
                          decl_ty ~documents ~uri text member
                        in
                        Option.bind rendered (parse_ty target))
                | None -> None
              in
              expr ~expected:field_expected ~ret value)
      | A.Expr_list elems ->
          let elem_expected =
            match expected with
            | Some { A.tdesc = A.Ty_slice (_, inner); _ }
            | Some { A.tdesc = A.Ty_array (_, inner); _ } ->
                Some inner
            | _ -> None
          in
          List.concat_map (expr ~expected:elem_expected ~ret) elems
      | A.Expr_vec (lane_ty, elems) ->
          List.concat_map (expr ~expected:(Some lane_ty) ~ret) elems
      | A.Expr_binary ((op : A.binop), a, b) -> (
          match op with
          | A.Eq | A.Not_eq | A.Lt | A.Le | A.Gt | A.Ge -> (
              if contains a.espan offset then
                match a.edesc with
                | A.Expr_dot_shorthand _ -> comparison_types b
                | _ -> expr ~expected:None ~ret a
              else
                match b.edesc with
                | A.Expr_dot_shorthand _ -> comparison_types a
                | _ -> expr ~expected:None ~ret b)
          | A.Add | A.Sub | A.Mul | A.Div | A.Rem | A.Add_wrap | A.Sub_wrap
          | A.Mul_wrap | A.Add_sat | A.Sub_sat | A.Mul_sat | A.Shl | A.Shr
          | A.Bit_and | A.Bit_xor | A.Bit_or | A.And | A.Is_type | A.Or ->
              expr ~expected:None ~ret a @ expr ~expected:None ~ret b)
      | A.Expr_unary (_, inner)
      | A.Expr_propagate inner
      | A.Expr_unwrap_optional inner
      | A.Expr_field (inner, _)
      | A.Expr_tuple_index (inner, _) ->
          expr ~expected:None ~ret inner
      | A.Expr_index (a, b) ->
          expr ~expected:None ~ret a @ expr ~expected:None ~ret b
      | A.Expr_range (a, b, _) ->
          Option.fold ~none:[] ~some:(expr ~expected:None ~ret) a
          @ Option.fold ~none:[] ~some:(expr ~expected:None ~ret) b
      | A.Expr_slice (a, lo, hi, _) ->
          expr ~expected:None ~ret a
          @ Option.fold ~none:[] ~some:(expr ~expected:None ~ret) lo
          @ Option.fold ~none:[] ~some:(expr ~expected:None ~ret) hi
      | A.Expr_block block | A.Expr_unsafe block | A.Expr_comptime block ->
          block_expr ~expected_decls ~expected ~ret block
      | A.Expr_if if_ -> (
          expr ~expected:None ~ret if_.if_cond
          @ block_expr ~expected_decls ~expected ~ret if_.if_then
          @
          match if_.if_else with
          | None -> []
          | Some (A.Else_block block) ->
              block_expr ~expected_decls ~expected ~ret block
          | Some (A.Else_if inner) -> expr ~expected ~ret inner)
      | A.Expr_switch (scrutinee, arms) ->
          expr ~expected:None ~ret scrutinee
          @ List.concat_map
              (fun (arm : A.arm) ->
                Option.fold ~none:[] ~some:(expr ~expected:None ~ret)
                  arm.arm_guard
                @ block_expr ~expected_decls ~expected ~ret arm.arm_body)
              arms
      | A.Expr_while (_, cond, _, body) ->
          expr ~expected:None ~ret cond @ block_expr ~expected:None ~ret body
      | A.Expr_closure (sig_, body) ->
          block_expr ~expected:None ~ret:sig_.ret body
      | A.Expr_intrinsic (_, args) ->
          List.concat_map (expr ~expected:None ~ret) args
      | A.Expr_asm (_, operands) ->
          List.concat_map (fun (v, _) -> expr ~expected:None ~ret v) operands
  and block_expr ?(expected_decls = []) ~expected ~ret (block : A.block) =
    let rec go = function
      | [] -> []
      | [ last ] -> stmt ~expected_decls ~expected ~ret last
      | head :: rest -> stmt ~expected:None ~ret head @ go rest
    in
    go block.bstmts
  and stmt ?(expected_decls = []) ~expected ~ret (stmt : A.stmt) =
    match stmt.sdesc with
    | A.Stmt_decl item -> item_expr item
    | A.Stmt_expr e -> expr ~expected_decls ~expected ~ret e
    | A.Stmt_defer e | A.Stmt_errdefer e -> expr ~expected:None ~ret e
    | A.Stmt_assign (assign_target, _, value) ->
        let target_decl =
          match assign_target with
          | A.Target_expr target_expr -> (
              match chain_of_expr target_expr with
              | Some chain ->
                  resolve_chain ~roots ~at:offset ~documents ~uri target text
                    chain
              | None -> None)
          | A.Target_pattern _ -> None
        in
        let target_ty =
          match target_decl with
          | Some decl ->
              let _, _, rendered = decl_ty ~documents ~uri text decl in
              Option.bind rendered (parse_ty target)
          | None -> None
        in
        (* An inferred binding carries no written type: the type of
           its initializer decides, so reassignment shorthand
           completes and resolves like the annotated form. *)
        let target_decls =
          match (target_ty, target_decl) with
          | None, Some decl -> of_decl ~roots ~documents ~uri target text decl
          | _ -> []
        in
        expr ~expected_decls:target_decls ~expected:target_ty ~ret value
    | A.Stmt_return e -> Option.fold ~none:[] ~some:(expr ~expected:ret ~ret) e
    | A.Stmt_break (_, e) ->
        Option.fold ~none:[] ~some:(expr ~expected_decls ~expected ~ret) e
    | A.Stmt_continue _ | A.Stmt_invalid -> []
    | A.Stmt_for (_, _, iterable, body) ->
        expr ~expected:None ~ret iterable @ block_expr ~expected:None ~ret body
  and item_expr (item : A.item) =
    match item.idesc with
    | A.Item_fn f ->
        Option.fold ~none:[]
          ~some:(block_expr ~expected:None ~ret:f.fsig.ret)
          f.fbody
    | A.Item_binding b ->
        Option.fold ~none:[] ~some:(expr ~expected:b.bty ~ret:None) b.binit
    | A.Item_test t -> block_expr ~expected:None ~ret:None t.test_body
    | A.Item_comptime (_, e) -> expr ~expected:None ~ret:None e
    | A.Item_struct _ | A.Item_enum _ | A.Item_type_alias _ | A.Item_invalid ->
        []
  in
  List.concat_map item_expr file.fitems
  |> List.sort_uniq (fun a b ->
      compare
        (a.duri, a.dspan.Va_base.Span.start_off)
        (b.duri, b.dspan.start_off))

let expected_enums_at = expected_at ~of_ty:enums_of_ty ~of_decl:enums_of_decl
let expected_types_at = expected_at ~of_ty:types_of_ty ~of_decl:types_of_decl

let scrutinee_enums ~roots ~documents ~uri target text (scrutinee : A.expr) =
  match scrutinee.edesc with
  | A.Expr_call (callee, _) -> (
      match chain_of_expr callee with
      | Some chain -> (
          match resolve_chain ~roots ~documents ~uri target text chain with
          | Some decl -> enums_of_decl ~roots ~documents ~uri target text decl
          | None -> [])
      | None -> [])
  | _ -> (
      match chain_of_expr scrutinee with
      | Some chain -> (
          match resolve_chain ~roots ~documents ~uri target text chain with
          | Some decl when decl.dkind = KEnum -> [ decl ]
          | Some decl -> enums_of_decl ~roots ~documents ~uri target text decl
          | None -> [])
      | None -> [])
