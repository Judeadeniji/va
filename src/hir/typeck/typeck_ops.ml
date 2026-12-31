open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types
open Typeck_expr_common

let check_unary ctx env op x span ~check_expr =
  let hx : Hir.expr = check_expr ctx env ~expected:None x in
  let ty =
    match op with
    | Ast.Neg ->
        if T.is_numeric hx.ety then hx.ety
        else (
          error ctx "E0305" span
            ("unary `-` on non-numeric type " ^ Hir_pp.ty_to_string hx.ety);
          Hir.Ty_invalid)
    | Ast.Not ->
        if hx.ety = Hir.Ty_bool then Hir.Ty_bool
        else (
          error ctx "E0305" span
            ("`!` on non-bool type " ^ Hir_pp.ty_to_string hx.ety);
          Hir.Ty_invalid)
    | Ast.Bit_not ->
        if T.is_int hx.ety then hx.ety
        else (
          error ctx "E0305" span
            ("`~` on non-integer type " ^ Hir_pp.ty_to_string hx.ety);
          Hir.Ty_invalid)
    | Ast.Addr -> Hir.Ty_pointer hx.ety
    | Ast.Deref -> (
        if ctx.unsafe_depth = 0 then
          error ctx "E0400" span
            "raw pointer dereference requires an unsafe block (D-SAF-12)";
        match hx.ety with
        | Hir.Ty_pointer inner
        | Hir.Ty_many_pointer inner
        | Hir.Ty_sentinel_pointer (_, inner) ->
            inner
        | Hir.Ty_optional inner -> inner
        | t ->
            error ctx "E0305" span
              ("dereference of non-pointer type " ^ Hir_pp.ty_to_string t);
            Hir.Ty_invalid)
  in
  mk ty (Hir.Expr_unary (op, hx)) span

let adapt_literal ctx (e : Hir.expr) (other : Hir.ty) : Hir.expr =
  match (e.edesc, other) with
  | Hir.Expr_literal (Hir.Lit_int, text), Hir.Ty_int width ->
      if not (T.int_literal_fits text width) then
        error ctx "E0306" e.espan
          ("integer literal " ^ text ^ " does not fit in "
         ^ Hir_pp.ty_to_string other);
      { e with ety = other }
  | Hir.Expr_literal (Hir.Lit_float, _), Hir.Ty_float _ ->
      { e with ety = other }
  | _ -> e

let check_binary ctx env ~expected op (a : Ast.expr) (b : Ast.expr) span
    ~check_expr =
  let ha : Hir.expr = check_expr ctx env ~expected a in
  let hb : Hir.expr = check_expr ctx env ~expected:(Some ha.ety) b in
  let ha = adapt_literal ctx ha hb.ety in
  let hb = adapt_literal ctx hb ha.ety in
  let same_numeric = T.is_numeric ha.ety && T.ty_equal ha.ety hb.ety in
  let ty =
    if ha.ety = Hir.Ty_invalid || hb.ety = Hir.Ty_invalid then Hir.Ty_invalid
    else
      match op with
      | Ast.And ->
          if ha.ety = Hir.Ty_bool && hb.ety = Hir.Ty_bool then Hir.Ty_bool
          else (
            error ctx "E0305" span "`&&` requires bool operands (D-CTL-1)";
            Hir.Ty_invalid)
      | Ast.Or -> (
          match ha.ety with
          | Hir.Ty_bool ->
              if hb.ety = Hir.Ty_bool then Hir.Ty_bool
              else (
                error ctx "E0305" span "`||` requires bool operands";
                Hir.Ty_invalid)
          | Hir.Ty_optional inner ->
              check_assignable ctx b.espan hb.ety inner "optional fallback";
              inner
          | _ ->
              error ctx "E0305" span
                ("`||` on " ^ Hir_pp.ty_to_string ha.ety
               ^ "; expected bool or ?T (D-TYP-9)");
              Hir.Ty_invalid)
      | Ast.Eq | Ast.Not_eq ->
          if
            T.assignable ctx ha.ety hb.ety
            || T.assignable ctx hb.ety ha.ety
            || ha.ety = Hir.Ty_null || hb.ety = Hir.Ty_null
          then Hir.Ty_bool
          else (
            error ctx "E0305" span
              ("cannot compare " ^ Hir_pp.ty_to_string ha.ety ^ " with "
             ^ Hir_pp.ty_to_string hb.ety);
            Hir.Ty_invalid)
      | Ast.Lt | Ast.Le | Ast.Gt | Ast.Ge ->
          if
            same_numeric
            || (ha.ety = Hir.Ty_str && hb.ety = Hir.Ty_str)
            || (ha.ety = Hir.Ty_char && hb.ety = Hir.Ty_char)
          then Hir.Ty_bool
          else (
            error ctx "E0305" span
              ("ordered comparison of " ^ Hir_pp.ty_to_string ha.ety ^ " and "
             ^ Hir_pp.ty_to_string hb.ety);
            Hir.Ty_invalid)
      | Ast.Add | Ast.Sub | Ast.Mul | Ast.Div | Ast.Rem ->
          if same_numeric then ha.ety
          else (
            error ctx "E0305" span
              ("arithmetic on " ^ Hir_pp.ty_to_string ha.ety ^ " and "
             ^ Hir_pp.ty_to_string hb.ety
             ^ "; operands must share a numeric type, no implicit conversion");
            Hir.Ty_invalid)
      | Ast.Add_wrap | Ast.Sub_wrap | Ast.Mul_wrap | Ast.Add_sat | Ast.Sub_sat
      | Ast.Mul_sat ->
          if T.is_int ha.ety && T.ty_equal ha.ety hb.ety then ha.ety
          else (
            error ctx "E0305" span
              "wrapping/saturating arithmetic is integer-only";
            Hir.Ty_invalid)
      | Ast.Shl | Ast.Shr ->
          if T.is_int ha.ety && T.is_int hb.ety then ha.ety
          else (
            error ctx "E0305" span "shifts require integer operands";
            Hir.Ty_invalid)
      | Ast.Bit_and | Ast.Bit_xor | Ast.Bit_or ->
          if
            (T.is_int ha.ety && T.ty_equal ha.ety hb.ety)
            || (ha.ety = Hir.Ty_bool && hb.ety = Hir.Ty_bool)
          then ha.ety
          else (
            error ctx "E0305" span
              ("bitwise operation on " ^ Hir_pp.ty_to_string ha.ety ^ " and "
             ^ Hir_pp.ty_to_string hb.ety);
            Hir.Ty_invalid)
  in
  mk ty (Hir.Expr_binary (op, ha, hb)) span

let check_list ctx env ~expected elems span ~check_expr =
  let elem_expected =
    match expected with
    | Some (Hir.Ty_slice (elem, _)) -> Some elem
    | Some (Hir.Ty_array (_, elem)) -> Some elem
    | _ -> None
  in
  let tuple_expected =
    match expected with Some (Hir.Ty_tuple ts) -> Some ts | _ -> None
  in
  let helems =
    List.mapi
      (fun i e ->
        let exp =
          match tuple_expected with
          | Some ts when i < List.length ts -> Some (List.nth ts i)
          | _ -> elem_expected
        in
        check_expr ctx env ~expected:exp e)
      elems
  in
  let ty =
    match expected with
    | Some (Hir.Ty_slice _ as t) ->
        List.iter
          (fun (e : Hir.expr) ->
            match t with
            | Hir.Ty_slice (elem, _) ->
                check_assignable ctx e.espan e.ety elem "list element"
            | _ -> ())
          helems;
        t
    | Some (Hir.Ty_array (n, elem) as t) ->
        (match n with
        | Some n when n <> List.length elems ->
            error ctx "E0300" span
              ("array literal has "
              ^ string_of_int (List.length elems)
              ^ " elements, expected " ^ string_of_int n)
        | _ -> ());
        List.iter
          (fun (e : Hir.expr) ->
            check_assignable ctx e.espan e.ety elem "list element")
          helems;
        t
    | Some (Hir.Ty_tuple ts as t) ->
        if List.length ts <> List.length elems then
          error ctx "E0300" span "tuple literal arity mismatch";
        t
    | _ -> (
        match helems with
        | [] -> Hir.Ty_array (Some 0, Hir.Ty_invalid)
        | first :: rest ->
            let elem =
              List.fold_left
                (fun acc (e : Hir.expr) ->
                  match T.unify ctx acc e.ety with
                  | Some t -> t
                  | None ->
                      error ctx "E0300" e.espan
                        "list elements must share a type (D-TYP-10)";
                      acc)
                first.ety rest
            in
            Hir.Ty_array (Some (List.length elems), elem))
  in
  mk ty (Hir.Expr_list helems) span

let check_record ctx env ~expected name fields span ~check_expr =
  let declared_fields, result_ty =
    match name with
    | Some path -> (
        let names = path_names path in
        match T.struct_fields ctx names with
        | Some fs -> (Some fs, Hir.Ty_named names)
        | None ->
            error ctx "E0200" span
              ("unknown struct `" ^ String.concat "." names ^ "`");
            (None, Hir.Ty_invalid))
    | None -> (
        match expected with
        | Some (Hir.Ty_named path as t) -> (T.struct_fields ctx path, t)
        | Some (Hir.Ty_record fs as t) ->
            ( Some
                (List.map
                   (fun (n, ty, opt) ->
                     { Hir.fname = n; fty = ty; foptional = opt; fspan = span })
                   fs),
              t )
        | _ -> (None, Hir.Ty_invalid))
  in
  let hfields =
    List.map
      (fun ((id : Ast.ident), (e : Ast.expr)) ->
        let field_ty =
          match declared_fields with
          | Some fs -> (
              match List.find_opt (fun f -> f.Hir.fname = id.Ast.name) fs with
              | Some f -> Some f.Hir.fty
              | None ->
                  error ctx "E0203" id.nspan
                    ("unknown field `" ^ id.name ^ "` in record literal");
                  None)
          | None -> None
        in
        let he : Hir.expr = check_expr ctx env ~expected:field_ty e in
        (match field_ty with
        | Some t -> check_assignable ctx e.espan he.ety t "field value"
        | None -> ());
        (id.Ast.name, he))
      fields
  in
  (match declared_fields with
  | Some fs ->
      List.iter
        (fun (f : Hir.field) ->
          if
            (not f.foptional)
            && not (List.exists (fun (n, _) -> n = f.fname) hfields)
          then
            error ctx "E0300" span
              ("missing field `" ^ f.fname ^ "` in record literal"))
        fs
  | None -> ());
  let ty =
    if result_ty <> Hir.Ty_invalid then result_ty
    else Hir.Ty_record (List.map (fun (n, e) -> (n, e.Hir.ety, false)) hfields)
  in
  mk ty (Hir.Expr_record (Option.map path_names name, hfields)) span

let check_intrinsic ctx env ~expected (id : Ast.ident) args span ~check_expr =
  let name = id.name in
  let hargs : Hir.expr list =
    List.map (check_expr ctx env ~expected:None) args
  in
  let usize = Hir.Ty_int Hir.Usize in
  let ty =
    match name with
    | "import" -> (
        match args with
        | [ { Ast.edesc = Ast.Expr_literal lit; _ } ] -> (
            match Typeck_fmt.decode_string_literal lit.ltext with
            | Some path -> Hir.Ty_module path
            | None -> Hir.Ty_module "?")
        | _ ->
            error ctx "E0318" span "@import takes one string literal path";
            Hir.Ty_invalid)
    | "size_of" | "align_of" -> usize
    | "offset_of" -> usize
    | "type_info" -> Hir.Ty_named [ "builtin"; "TypeInfo" ]
    | "atomic_lock_free" -> Hir.Ty_bool
    | "is_error" -> (
        match hargs with
        | [ arg ] -> (
            match arg.ety with
            | Hir.Ty_error_union _ -> Hir.Ty_bool
            | t ->
                error ctx "E0318" span
                  ("@is_error on non-error-union type " ^ Hir_pp.ty_to_string t);
                Hir.Ty_invalid)
        | _ ->
            error ctx "E0318" span "@is_error takes one argument";
            Hir.Ty_invalid)
    | "int_cast" | "truncate" | "bit_cast" -> (
        match expected with
        | Some t -> t
        | None ->
            error ctx "E0318" span
              ("@" ^ name
             ^ " needs an expected target type (annotation or return type)");
            Hir.Ty_invalid)
    | "ptr_cast" ->
        if ctx.unsafe_depth = 0 then
          error ctx "E0400" span "@ptr_cast requires an unsafe block (D-SAF-12)";
        Option.value expected ~default:Hir.Ty_invalid
    | "byte_swap" | "clz" | "ctz" | "pop_count" -> (
        match hargs with
        | [ arg ] when T.is_int arg.ety -> arg.ety
        | _ ->
            error ctx "E0318" span ("@" ^ name ^ " takes one integer argument");
            Hir.Ty_invalid)
    | "volatile_load" -> (
        match hargs with
        | [ arg ] -> (
            match arg.ety with
            | Hir.Ty_pointer inner | Hir.Ty_many_pointer inner -> inner
            | _ ->
                error ctx "E0318" span "@volatile_load takes a pointer";
                Hir.Ty_invalid)
        | _ -> Hir.Ty_invalid)
    | "volatile_store" -> Hir.Ty_void
    | _ ->
        error ctx "E0318" span
          ("unknown intrinsic `@" ^ name
         ^ "`; the intrinsic set is closed (D-MET-3)");
        Hir.Ty_invalid
  in
  mk ty (Hir.Expr_intrinsic (name, hargs)) span
