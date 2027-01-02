open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types
open Typeck_expr_common

let rec check_unary ctx env ~expected op x span ~check_expr =
  (* Negative literal: fold sign into the literal and check magnitude
     against the signed bound so the i64 minimum is writable and does
     not trap as a runtime negation (D-TYP-1). *)
  let rec payload_ty = function
    | Hir.Ty_optional inner -> payload_ty inner
    | Hir.Ty_error_union (success, _) -> payload_ty success
    | t -> t
  in
  match (op, x.Ast.edesc, Option.map payload_ty expected) with
  | Ast.Neg, Ast.Expr_literal lit, Some (Hir.Ty_int width)
    when lit.Ast.lkind = Ast.Lit_int ->
      if not (T.int_literal_fits ("-" ^ lit.Ast.ltext) width) then
        error ctx "E0306" x.Ast.espan
          ("integer literal -" ^ lit.Ast.ltext ^ " does not fit in "
          ^ Hir_pp.ty_to_string (Hir.Ty_int width));
      mk (Hir.Ty_int width)
        (Hir.Expr_literal (Hir.Lit_int, "-" ^ lit.Ast.ltext))
        span
  | Ast.Neg, Ast.Expr_literal lit, None
    when lit.Ast.lkind = Ast.Lit_int
         && not (T.int_literal_fits lit.Ast.ltext Hir.I32) -> (
      (* No expected type and the magnitude alone overflows i32: fold
         the sign and widen by value, matching check_literal, so
         -2147483648 and the i64 minimum are exact instead of a
         truncating literal plus a panicking negation. *)
      let text = "-" ^ lit.Ast.ltext in
      match T.int_literal_default_width text with
      | Some width ->
          mk (Hir.Ty_int width) (Hir.Expr_literal (Hir.Lit_int, text)) span
      | None ->
          error ctx "E0306" x.Ast.espan
            ("integer literal " ^ text ^ " does not fit in i64");
          mk (Hir.Ty_int Hir.I64) (Hir.Expr_literal (Hir.Lit_int, text)) span)
  | _ -> check_unary_rest ctx env ~expected op x span ~check_expr

and check_unary_rest ctx env ~expected op x span ~check_expr =
  (* Taking an address exposes the declared type and lets callees mutate
     through it: narrowed type no longer applies (D-ERR-3). *)
  (match op with
  | Ast.Addr -> (
      let rec place_key (e : Ast.expr) =
        match e.Ast.edesc with
        | Ast.Expr_name ids ->
            Some (String.concat "." (List.map (fun i -> i.Ast.name) ids))
        | Ast.Expr_field (base, id) ->
            Option.map (fun k -> k ^ "." ^ id.Ast.name) (place_key base)
        | Ast.Expr_index (base, _) -> place_key base
        | _ -> None
      in
      match place_key x with
      | Some key ->
          (* Invalidate narrowing of the place and every ancestor:
             [&h.u.inner] exposes [h.u]'s payload storage. *)
          let parts = String.split_on_char '.' key in
          let rec ancestors prefix = function
            | [] -> ()
            | part :: rest ->
                let key = if prefix = "" then part else prefix ^ "." ^ part in
                invalidate_narrowing_exact ctx env key;
                ancestors key rest
          in
          ancestors "" parts
      | None -> ())
  | _ -> ());
  let hx : Hir.expr =
    check_expr ctx env ~expected:(if op = Ast.Addr then None else expected) x
  in
  let ty =
    match op with
    | Ast.Neg ->
        if T.is_numeric hx.ety then hx.ety
        else if
          match hx.ety with
          | Hir.Ty_vec (lane, _) -> T.is_numeric lane
          | _ -> false
        then hx.ety
        else (
          error ctx "E0305" span
            ("unary `-` on non-numeric type " ^ Hir_pp.ty_to_string hx.ety);
          Hir.Ty_invalid)
    | Ast.Not ->
        if hx.ety = Hir.Ty_bool then Hir.Ty_bool
        else if
          match hx.ety with Hir.Ty_vec (Hir.Ty_bool, _) -> true | _ -> false
        then hx.ety
        else (
          error ctx "E0305" span
            ("`!` on non-bool type " ^ Hir_pp.ty_to_string hx.ety);
          Hir.Ty_invalid)
    | Ast.Bit_not ->
        if T.is_int hx.ety then hx.ety
        else if
          match hx.ety with Hir.Ty_vec (lane, _) -> T.is_int lane | _ -> false
        then hx.ety
        else (
          error ctx "E0305" span
            ("`~` on non-integer type " ^ Hir_pp.ty_to_string hx.ety);
          Hir.Ty_invalid)
    | Ast.Addr ->
        if through_optional x then error_pointer_into_optional ctx span;
        (match union_payload_place ctx env ~root_counts:false x with
        | Some kind -> error_pointer_into_union ctx span kind
        | None -> ());
        (match root_decl env x with
        | Some (Name_res.Decl_const | Name_res.Decl_comptime_const)
          when ctx.unsafe_depth = 0 && ctx.receiver_addr_span <> Some span ->
            error ctx "E0400" span
              "taking a mutable pointer to a `const` value requires an \
               unsafe                block, because VA has no read-only \
               pointer type yet. Take a                slice instead, which \
               keeps the constness as `[]const T`"
        | _ -> ());
        (match x.Ast.edesc with
        | Ast.Expr_index (base, _) -> (
            let hb = check_expr ctx env ~expected:None base in
            match hb.ety with
            | Hir.Ty_vec _ ->
                error ctx "E0305" span
                  "a vector lane has no address. Read it with v[i] or store \
                   the vector to a slice"
            | _ -> ())
        | _ -> ());
        Hir.Ty_pointer hx.ety
    | Ast.Deref -> (
        let rec root_name (e : Ast.expr) =
          match e.Ast.edesc with
          | Ast.Expr_name [ id ] -> Some id.Ast.name
          | Ast.Expr_field (base, _) | Ast.Expr_index (base, _) ->
              root_name base
          | _ -> None
        in
        let callback_place =
          match root_name x with
          | Some name -> List.mem name ctx.callback_params
          | None -> false
        in
        if
          ctx.unsafe_depth = 0 && (not callback_place)
          && ctx.receiver_deref_span <> Some span
        then
          error ctx "E0400" span
            (match hx.ety with
            | Hir.Ty_pointer (Hir.Ty_vec _ as vty)
            | Hir.Ty_many_pointer (Hir.Ty_vec _ as vty) ->
                "raw pointer dereference of a " ^ Hir_pp.ty_to_string vty
                ^ " requires an unsafe block. In safe code, move vectors \
                   through a slice with @vec_load and @vec_store"
            | _ -> "raw pointer dereference requires an unsafe block");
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

let adapt_literal = Typeck_ops_bits.adapt_literal

(* The type a checked operand denotes, when it denotes one: a type
   expression, a type name, or a module member that is a type. [void]
   counts only opposite another type, because it is also a value. *)
let denoted_type ctx (ast : Ast.expr) (h : Hir.expr) : Hir.ty option =
  let resolve_path names =
    let scratch = { ctx with diags = ref [] } in
    let ty =
      T.resolve_ty scratch
        {
          Ast.tdesc =
            Ast.Ty_name
              (List.map (fun n -> { Ast.name = n; nspan = ast.espan }) names);
          tspan = ast.espan;
        }
    in
    if ty = Hir.Ty_invalid then None else Some ty
  in
  match h.edesc with
  | Hir.Expr_type t -> Some t
  | Hir.Expr_name names when h.ety = Hir.Ty_type -> resolve_path names
  | Hir.Expr_field _ when h.ety = Hir.Ty_type ->
      let rec flatten (e : Hir.expr) =
        match e.edesc with
        | Hir.Expr_name names -> Some names
        | Hir.Expr_field (recv, field) ->
            Option.map (fun p -> p @ [ field ]) (flatten recv)
        | _ -> None
      in
      Option.bind (flatten h) resolve_path
  | _ -> (
      match ast.edesc with
      | Ast.Expr_name [ id ] when id.name = "void" -> Some Hir.Ty_void
      | _ -> None)

let check_binary_value ctx env op (a : Ast.expr) (b : Ast.expr) span
    (ha : Hir.expr) (hb : Hir.expr) =
  let same_numeric = T.is_numeric ha.ety && T.ty_equal ha.ety hb.ety in
  let vec_ty =
    match (ha.ety, hb.ety) with
    | Hir.Ty_vec (lane, n), Hir.Ty_vec (lane2, n2) ->
        if not (T.ty_equal lane lane2 && n = n2) then (
          error ctx "E0305" span
            ("vector operands must share a type, got "
           ^ Hir_pp.ty_to_string ha.ety ^ " and " ^ Hir_pp.ty_to_string hb.ety);
          Some Hir.Ty_invalid)
        else
          Some
            (match op with
            | Ast.Add | Ast.Sub | Ast.Mul | Ast.Div | Ast.Rem ->
                if T.is_numeric lane then ha.ety
                else (
                  error ctx "E0305" span
                    "arithmetic on mask lanes; use &, |, ^ on vec(bool, N)";
                  Hir.Ty_invalid)
            | Ast.Add_wrap | Ast.Sub_wrap | Ast.Mul_wrap | Ast.Add_sat
            | Ast.Sub_sat | Ast.Mul_sat ->
                if T.is_int lane then ha.ety
                else (
                  error ctx "E0305" span
                    "wrapping/saturating arithmetic is integer-only";
                  Hir.Ty_invalid)
            | Ast.Shl | Ast.Shr ->
                if T.is_int lane then ha.ety
                else (
                  error ctx "E0305" span "shifts require integer lanes";
                  Hir.Ty_invalid)
            | Ast.Bit_and | Ast.Bit_xor | Ast.Bit_or ->
                if T.is_int lane || lane = Hir.Ty_bool then ha.ety
                else (
                  error ctx "E0305" span "bitwise operation on float lanes";
                  Hir.Ty_invalid)
            | Ast.And | Ast.Or ->
                if lane = Hir.Ty_bool then ha.ety
                else (
                  error ctx "E0305" span
                    "`&&`/`||` on vectors require vec(bool, N) masks";
                  Hir.Ty_invalid)
            | Ast.Eq | Ast.Not_eq | Ast.Lt | Ast.Le | Ast.Gt | Ast.Ge ->
                if T.is_numeric lane || lane = Hir.Ty_bool then
                  Hir.Ty_vec (Hir.Ty_bool, n)
                else Hir.Ty_invalid
            | Ast.Is_type -> Hir.Ty_bool)
    | Hir.Ty_vec (lane, n), scalar
      when (op = Ast.Shl || op = Ast.Shr) && T.is_int lane && T.is_int scalar ->
        Some ha.ety
    | Hir.Ty_vec _, scalar ->
        let verb =
          match op with
          | Ast.Add -> "add"
          | Ast.Sub -> "subtract"
          | Ast.Mul -> "multiply"
          | Ast.Div -> "divide"
          | _ -> "combine"
        in
        error ctx "E0305" span
          (Printf.sprintf
             "cannot %s %s to %s. Broadcast the scalar first: v + @splat(%s, 1)"
             verb
             (Hir_pp.ty_to_string scalar)
             (Hir_pp.ty_to_string ha.ety)
             (Hir_pp.ty_to_string ha.ety));
        Some Hir.Ty_invalid
    | scalar, Hir.Ty_vec _ ->
        error ctx "E0305" span
          (Printf.sprintf
             "cannot combine %s with %s. Broadcast the scalar first with \
              @splat(%s, x)"
             (Hir_pp.ty_to_string scalar)
             (Hir_pp.ty_to_string hb.ety)
             (Hir_pp.ty_to_string hb.ety));
        Some Hir.Ty_invalid
    | _ -> None
  in
  let ty =
    if ha.ety = Hir.Ty_invalid || hb.ety = Hir.Ty_invalid then Hir.Ty_invalid
    else
      match vec_ty with
      | Some t -> t
      | None -> (
          match op with
          | Ast.And ->
              if ha.ety = Hir.Ty_bool && hb.ety = Hir.Ty_bool then Hir.Ty_bool
              else (
                error ctx "E0305" span "`&&` requires bool operands";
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
                   ^ "; expected bool or ?T");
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
                  ("ordered comparison of " ^ Hir_pp.ty_to_string ha.ety
                 ^ " and " ^ Hir_pp.ty_to_string hb.ety);
                Hir.Ty_invalid)
          | Ast.Add | Ast.Sub | Ast.Mul | Ast.Div | Ast.Rem ->
              if same_numeric then ha.ety
              else (
                error ctx "E0305" span
                  ("arithmetic on " ^ Hir_pp.ty_to_string ha.ety ^ " and "
                 ^ Hir_pp.ty_to_string hb.ety
                 ^ "; operands must share a numeric type, no implicit \
                    conversion");
                Hir.Ty_invalid)
          | Ast.Add_wrap | Ast.Sub_wrap | Ast.Mul_wrap | Ast.Add_sat
          | Ast.Sub_sat | Ast.Mul_sat ->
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
          | Ast.Is_type -> Hir.Ty_bool
          | Ast.Bit_and | Ast.Bit_xor | Ast.Bit_or ->
              if
                (T.is_int ha.ety && T.ty_equal ha.ety hb.ety)
                || (ha.ety = Hir.Ty_bool && hb.ety = Hir.Ty_bool)
              then ha.ety
              else (
                error ctx "E0305" span
                  ("bitwise operation on " ^ Hir_pp.ty_to_string ha.ety
                 ^ " and " ^ Hir_pp.ty_to_string hb.ety);
                Hir.Ty_invalid))
  in
  mk ty (Hir.Expr_binary (op, ha, hb)) span

let check_binary ctx env ~expected op (a : Ast.expr) (b : Ast.expr) span
    ~check_expr =
  if op = Ast.Is_type then (
    let a_type_shaped =
      match a.Ast.edesc with
      | Ast.Expr_type _ -> true
      | Ast.Expr_name path -> (
          match List.rev path with
          | last :: _ ->
              String.length last.Ast.name > 0
              && last.Ast.name.[0] >= 'A'
              && last.Ast.name.[0] <= 'Z'
              || List.mem last.Ast.name
                   [
                     "i8";
                     "i16";
                     "i32";
                     "i64";
                     "isize";
                     "u8";
                     "u16";
                     "u32";
                     "u64";
                     "usize";
                     "f32";
                     "f64";
                     "bool";
                     "char";
                     "str";
                     "void";
                     "never";
                     "error";
                     "type";
                   ]
          | [] -> false)
      | Ast.Expr_field (_, field) ->
          String.length field.Ast.name > 0
          && field.Ast.name.[0] >= 'A'
          && field.Ast.name.[0] <= 'Z'
      | _ -> false
    in
    let ha : Hir.expr =
      check_expr ctx env ~expected:(if a_type_shaped then None else expected) a
    in
    let member =
      match b.Ast.edesc with
      | Ast.Expr_type ty -> T.resolve_ty ctx ty
      | _ -> Hir.Ty_invalid
    in
    (* [is] names a member at any layer: [v is i32] on [?i32 | E]
       tests success, present, and i32 in one check, the composed
       form of the chained checks. *)
    let rec is_member ty =
      match ty with
      | Hir.Ty_union members ->
          (not
             (List.for_all
                (function Hir.Ty_literal _ -> true | _ -> false)
                members))
          && List.exists (fun m -> T.ty_equal member m || is_member m) members
      | Hir.Ty_error_union (success, set) ->
          T.ty_equal member success || member = Hir.Ty_error
          || List.exists (fun path -> T.ty_equal member (Hir.Ty_named path)) set
          || is_member success
      | Hir.Ty_optional inner ->
          T.ty_equal member inner || member = Hir.Ty_null || is_member inner
      | _ -> false
    in
    let is_member = is_member ha.ety in
    if not is_member then
      error ctx "E0305" span
        ("`is " ^ Hir_pp.ty_to_string member ^ "` does not apply to "
       ^ Hir_pp.ty_to_string ha.ety
       ^ ". The `is` test names one member of a union, for example `x \
          is            i32` when `x` has type `i32 | str`");
    let hb : Hir.expr =
      { Hir.ety = member; edesc = Hir.Expr_type member; espan = b.Ast.espan }
    in
    mk Hir.Ty_bool (Hir.Expr_binary (op, ha, hb)) span)
  else
    (* A redundant null check on an already-narrowed place stays a
       real comparison on the declared type; checking the [null]
       operand against the narrowed type would error, and folding to
       a literal would lose branch refinement for must-consume. *)
    let null_cmp =
      match op with
      | Ast.Eq | Ast.Not_eq -> (
          let place =
            match (a.Ast.edesc, b.Ast.edesc) with
            | _, Ast.Expr_null -> Some a
            | Ast.Expr_null, _ -> Some b
            | _ -> None
          in
          match place with
          | Some place -> (
              match
                ( Typeck_narrow.is_null_known ctx env place,
                  Typeck_narrow.declared_place_of ctx env place )
              with
              | Some _, Some (_, declared, _) ->
                  let hp : Hir.expr = check_expr ctx env ~expected:None place in
                  let hp = { hp with Hir.ety = declared } in
                  let hn = mk declared Hir.Expr_null span in
                  let ha, hb = if place == a then (hp, hn) else (hn, hp) in
                  Some (check_binary_value ctx env op a b span ha hb)
              | _ -> None)
          | None -> None)
      | _ -> None
    in
    match null_cmp with
    | Some result -> result
    | None -> (
        (* Arithmetic operands inherit the expected type so literal
       arithmetic widens: [take(2 - 2 + 1)] for an [i64] parameter.
       Comparison operands do not: the expected type there is [bool],
       and a type operand must not be checked against it. *)
        let operand_expected =
          match op with
          | Ast.Eq | Ast.Not_eq | Ast.Lt | Ast.Le | Ast.Gt | Ast.Ge -> None
          | _ -> expected
        in
        let ha : Hir.expr = check_expr ctx env ~expected:operand_expected a in
        let ctx_b =
          match op with
          | Ast.And ->
              Typeck_narrow.apply ctx
                (Typeck_narrow.facts_of ctx env a)
                ~then_side:true
          | Ast.Or ->
              Typeck_narrow.apply ctx
                (Typeck_narrow.facts_of ctx env a)
                ~then_side:false
          | _ -> ctx
        in
        let hb : Hir.expr = check_expr ctx_b env ~expected:(Some ha.ety) b in
        let ha = adapt_literal ctx ha hb.ety in
        let hb = adapt_literal ctx hb ha.ety in
        (* Type comparison: [T == i32] and [T != str] fold to a
       compile-time bool. Identity is nominal and canonical: aliases
       expand, re-exports name the original declaration, and distinct
       structs with identical fields are different types. *)
        let type_cmp =
          match op with
          | Ast.Eq | Ast.Not_eq | Ast.Lt | Ast.Le | Ast.Gt | Ast.Ge -> (
              let ta = denoted_type ctx a ha in
              let tb = denoted_type ctx b hb in
              let a_is_type = ha.ety = Hir.Ty_type in
              let b_is_type = hb.ety = Hir.Ty_type in
              match (ta, tb) with
              | Some x, Some y when a_is_type || b_is_type -> (
                  match op with
                  | Ast.Eq -> Some (T.ty_equal x y)
                  | Ast.Not_eq -> Some (not (T.ty_equal x y))
                  | _ ->
                      error ctx "E0305" span
                        ("types have no order, so `" ^ Hir_pp.ty_to_string x
                       ^ "` cannot be compared with `" ^ Hir_pp.ty_to_string y
                       ^ "` this way. Use `==` or `!=` to compare types");
                      Some false)
              | Some _, None when a_is_type ->
                  error ctx "E0305" span
                    ("this compares a type with a value of type "
                   ^ Hir_pp.ty_to_string hb.ety
                   ^ ". Compare two types, for example `T == i32`, or test a \
                      union value with `x is i32`");
                  Some false
              | None, Some _ when b_is_type ->
                  error ctx "E0305" span
                    ("this compares a value of type "
                   ^ Hir_pp.ty_to_string ha.ety
                   ^ " with a type. Compare two types, for example `T == i32`, \
                      or test a union value with `x is i32`");
                  Some false
              | _ -> None)
          | _ -> None
        in
        match type_cmp with
        | Some value ->
            mk Hir.Ty_bool
              (Hir.Expr_literal (Hir.Lit_bool, string_of_bool value))
              span
        | None -> check_binary_value ctx env op a b span ha hb)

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
    | Some (Hir.Ty_tuple ts) ->
        if List.length ts <> List.length elems then
          error ctx "E0300" span "tuple literal arity mismatch";
        (* Fill [Ty_invalid] holes in a partial tuple expectation
           (destructuring a list literal) from the inferred elements. *)
        let rec refine expected actual =
          match (expected, actual) with
          | Hir.Ty_invalid, t -> t
          | Hir.Ty_tuple xs, Hir.Ty_tuple ys
            when List.length xs = List.length ys ->
              Hir.Ty_tuple (List.map2 refine xs ys)
          | t, _ -> t
        in
        if List.length ts = List.length helems then
          Hir.Ty_tuple
            (List.map2 (fun t (e : Hir.expr) -> refine t e.ety) ts helems)
        else Hir.Ty_tuple ts
    | _ -> (
        (* D-TYP-10: without an expected type, a heterogeneous bracket
           literal and a single-element bracket are tuples; a homogeneous
           multi-element bracket is an array of known size. *)
        match helems with
        | [] -> Hir.Ty_array (Some 0, Hir.Ty_invalid)
        | [ single ] -> Hir.Ty_tuple [ single.ety ]
        | first :: rest -> (
            let elem =
              List.fold_left
                (fun acc (e : Hir.expr) ->
                  match acc with None -> None | Some a -> T.unify ctx a e.ety)
                (Some first.ety) rest
            in
            match elem with
            | Some elem -> Hir.Ty_array (Some (List.length elems), elem)
            | None ->
                Hir.Ty_tuple (List.map (fun (e : Hir.expr) -> e.Hir.ety) helems)
            ))
  in
  mk ty (Hir.Expr_list helems) span

let check_record ctx env ~expected name fields span ~check_expr =
  let rec dup_check seen = function
    | [] -> ()
    | (id, _) :: rest ->
        if List.mem id.Ast.name seen then
          error ctx "E0300" id.Ast.nspan
            ("duplicate field `" ^ id.Ast.name ^ "` in record literal");
        dup_check (id.Ast.name :: seen) rest
  in
  dup_check [] fields;
  (match name with
  | Some (head :: _ :: _) when T.is_unimported_stdlib ctx head.Ast.name ->
      T.error_unimported_stdlib ctx span head.Ast.name
  | _ -> ());
  let struct_path =
    match name with
    | Some path ->
        let names = path_names path in
        Some
          (Option.value
             (T.resolve_named_path_checked ctx span names)
             ~default:names)
    | None -> (
        match expected with Some (Hir.Ty_named p) -> Some p | _ -> None)
  in
  let declared_fields, result_ty =
    match name with
    | Some path -> (
        let names = Option.value struct_path ~default:(path_names path) in
        match T.struct_fields ctx names with
        | Some fs -> (Some fs, Hir.Ty_named names)
        | None ->
            (match names with
            | head :: _ when T.is_unimported_stdlib ctx head -> ()
            | _ ->
                error ctx "E0200" span
                  ("unknown struct `" ^ String.concat "." names ^ "`"));
            (None, Hir.Ty_invalid))
    | None -> (
        match expected with
        | Some (Hir.Ty_named path as t) -> (T.struct_fields ctx path, t)
        | Some (Hir.Ty_record fs as t) ->
            ( Some
                (List.map
                   (fun (n, ty, opt) ->
                     {
                       Hir.fname = n;
                       fvis = Hir.Pub;
                       fty = ty;
                       foptional = opt;
                       fspan = span;
                     })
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
              | Some f ->
                  (match struct_path with
                  | Some p -> T.check_field_vis ctx p f id.nspan
                  | None -> ());
                  Some f.Hir.fty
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
    else
      Hir.Ty_record
        (List.sort
           (fun (a, _, _) (b, _, _) -> String.compare a b)
           (List.map (fun (n, e) -> (n, e.Hir.ety, false)) hfields))
  in
  mk ty (Hir.Expr_record (struct_path, hfields)) span

let int_bits = Typeck_ops_bits.int_bits
let prim_bits = Typeck_ops_bits.prim_bits

let check_intrinsic ctx env ~expected (id : Ast.ident) args span ~check_expr =
  let name = id.name in
  let usize = Hir.Ty_int Hir.Usize in
  let arity_error expected_n =
    error ctx "E0318" span
      (Printf.sprintf "@%s takes %d argument(s), got %d" name expected_n
         (List.length args))
  in
  let type_arg_of = function
    | { Ast.edesc = Ast.Expr_type ty; _ } -> Some (T.resolve_ty ctx ty)
    | _ -> None
  in
  (* Type-taking intrinsics: the type (and field for @offset_of) are
     payload, not value arguments (D-MET-3). *)
  let ty_arg, field, value_args =
    match name with
    | "size_of" | "align_of" | "type_info" | "atomic_lock_free"
    | "is_zero_valid" | "is_any_bits_valid" -> (
        match args with
        | [ a ] -> (
            match type_arg_of a with
            | Some t -> (Some t, None, [])
            | None ->
                error ctx "E0318" span
                  ("@" ^ name ^ " takes a type argument, e.g. @" ^ name
                 ^ "(i32)");
                (None, None, []))
        | _ ->
            arity_error 1;
            (None, None, []))
    | "offset_of" -> (
        match args with
        | [ a; { Ast.edesc = Ast.Expr_name [ field_id ]; _ } ] -> (
            match type_arg_of a with
            | Some t ->
                (match t with
                | Hir.Ty_named path -> (
                    match T.struct_fields ctx path with
                    | Some fields
                      when List.exists
                             (fun (f : Hir.field) ->
                               f.fname = field_id.Ast.name)
                             fields ->
                        let f =
                          List.find
                            (fun (f : Hir.field) -> f.fname = field_id.Ast.name)
                            fields
                        in
                        T.check_field_vis ctx path f field_id.Ast.nspan
                    | Some _ ->
                        error ctx "E0203" field_id.Ast.nspan
                          ("unknown field `" ^ field_id.Ast.name ^ "` in "
                         ^ Hir_pp.ty_to_string t)
                    | None ->
                        error ctx "E0318" span
                          ("@offset_of requires a struct type, got "
                         ^ Hir_pp.ty_to_string t))
                | Hir.Ty_record fields ->
                    if
                      not
                        (List.exists
                           (fun (n, _, _) -> n = field_id.Ast.name)
                           fields)
                    then
                      error ctx "E0203" field_id.Ast.nspan
                        ("unknown field `" ^ field_id.Ast.name ^ "`")
                | _ ->
                    error ctx "E0318" span
                      ("@offset_of requires a struct type, got "
                     ^ Hir_pp.ty_to_string t));
                (Some t, Some field_id.Ast.name, [])
            | None ->
                error ctx "E0318" span
                  "@offset_of takes a type and a field name, e.g. \
                   @offset_of(Point, x)";
                (None, None, []))
        | _ ->
            arity_error 2;
            (None, None, []))
    | "vec_load" -> (
        match args with
        | [ a; xs; off ] -> (
            match type_arg_of a with
            | Some t -> (Some t, None, [ xs; off ])
            | None ->
                error ctx "E0318" span
                  "@vec_load takes a vector type first, for example \
                   @vec_load(vec(f32, 4), xs, 0)";
                (None, None, [ xs; off ]))
        | _ ->
            arity_error 3;
            (None, None, []))
    | "splat" | "drop_value" | "zero_if_must_consume" | "frozen_size"
    | "frozen_copy" -> (
        match args with
        | [ a; v ] -> (
            match type_arg_of a with
            | Some t -> (Some t, None, [ v ])
            | None ->
                error ctx "E0318" span ("@" ^ name ^ " takes a type and a value");
                (None, None, []))
        | [ a; v; w ] when name = "frozen_copy" -> (
            match type_arg_of a with
            | Some t -> (Some t, None, [ v; w ])
            | None -> (None, None, []))
        | _ ->
            arity_error 2;
            (None, None, []))
    | "name_of" -> (None, None, [])
    | "type_eq" -> (None, None, [])
    | _ -> (None, None, args)
  in
  let hargs : Hir.expr list =
    let expecteds = Typeck_ops_vec.expected_args name ty_arg expected in
    List.mapi
      (fun i a ->
        let arg_expected =
          match expecteds with
          | Some exps -> (
              match List.nth_opt exps i with Some e -> e | None -> None)
          | None ->
              if name = "const_cast" && i = 0 then
                Option.map Typeck_ops_const_cast.expected expected
              else if i = 0 || Typeck_ops_float.is_float_intrinsic name then
                expected
              else None
        in
        check_expr ctx env ~expected:arg_expected a)
      value_args
  in
  let vec_result =
    match name with
    | "vec_load" | "vec_store" | "shuffle" | "select" | "reduce_add"
    | "reduce_mul" | "reduce_min" | "reduce_max" | "reduce_and" | "reduce_or"
    | "reduce_xor" ->
        Typeck_ops_vec.check ctx span name ty_arg args hargs
    | _ -> None
  in
  let one_arg () =
    match hargs with
    | [ a ] -> Some a
    | _ ->
        arity_error 1;
        None
  in
  let name_of_result =
    if name = "name_of" then
      Typeck_name_of.decl_name ctx env args span ~check_expr
    else None
  in
  (* [@type_eq(A, B)] is the explicit form of [A == B] for types.
     [@type_eq(value, T)] is reflection: whether the type of [value]
     is [T]. The value is typechecked but not evaluated, so asking
     about a call does not call it. Either way the answer is a
     compile-time bool decided here. *)
  let type_eq_result =
    if name <> "type_eq" then None
    else
      match args with
      | [ a; b ] -> (
          let b_ty =
            match type_arg_of b with
            | Some _ as t -> t
            | None ->
                let hb : Hir.expr = check_expr ctx env ~expected:None b in
                if hb.ety = Hir.Ty_type then denoted_type ctx b hb else None
          in
          let a_ty =
            match type_arg_of a with
            | Some _ as t -> t
            | None ->
                let ha : Hir.expr = check_expr ctx env ~expected:None a in
                if ha.ety = Hir.Ty_type then denoted_type ctx a ha
                else if ha.ety = Hir.Ty_invalid then None
                else Some ha.ety
          in
          match (a_ty, b_ty) with
          | Some x, Some y -> Some (T.ty_equal x y)
          | Some _, None ->
              error ctx "E0318" b.Ast.espan
                "@type_eq second argument is a type, for example \
                 @type_eq(value, i32) or @type_eq(T, i32)";
              Some false
          | None, _ -> Some false)
      | _ ->
          arity_error 2;
          Some false
  in
  (* A redundant [@is_error] on an already-narrowed place stays a
     real tag test on the declared union instead of erroring on the
     narrowed type; folding to a literal would lose branch
     refinement for must-consume. *)
  let is_error_result =
    if name <> "is_error" then None
    else
      match args with
      | [ arg ] -> Typeck_narrow.is_error_known ctx env arg
      | _ -> None
  in
  let ty =
    match name with
    | "import" -> (
        if ctx.in_fn_body then
          error ctx "E0202" span "@import is only allowed at file scope";
        match args with
        | [ { Ast.edesc = Ast.Expr_literal lit; _ } ] -> (
            match Typeck_fmt.decode_string_literal lit.ltext with
            | Some path -> Hir.Ty_module path
            | None -> Hir.Ty_module "?")
        | _ ->
            error ctx "E0318" span "@import takes one string literal path";
            Hir.Ty_invalid)
    | "size_of" | "align_of" | "offset_of" -> usize
    | "is_zero_valid" | "is_any_bits_valid" -> Hir.Ty_bool
    | "type_eq" -> Hir.Ty_bool
    | "type_info" ->
        (* Provisional shape: docs name @type_info but never define
           TypeInfo fields; size/align only, flagged for decision. *)
        Hir.Ty_record [ ("size", usize, false); ("align", usize, false) ]
    | "name_of" -> (
        match name_of_result with
        | Some _ -> Hir.Ty_str
        | None -> Hir.Ty_invalid)
    | "variant_of" -> (
        match one_arg () with
        | Some arg -> (
            match arg.ety with
            | Hir.Ty_named path
              when T.enum_variants ctx path <> None
                   || Hir.builtin_variant_names path <> None ->
                Hir.Ty_str
            | t ->
                error ctx "E0318" span
                  ("@variant_of takes an enum value and returns its variant \
                    name as a str, for example `@variant_of(color)`. Got "
                 ^ Hir_pp.ty_to_string t);
                Hir.Ty_invalid)
        | None -> Hir.Ty_invalid)
    | "is_error" -> (
        match (is_error_result, one_arg ()) with
        | Some _, Some _ -> Hir.Ty_bool
        | None, Some arg -> (
            match arg.ety with
            | Hir.Ty_error_union _ -> Hir.Ty_bool
            | t ->
                error ctx "E0318" span
                  ("@is_error on non-error-union type " ^ Hir_pp.ty_to_string t);
                Hir.Ty_invalid)
        | _, None -> Hir.Ty_invalid)
    | "int_cast" | "truncate" | "bit_cast" -> (
        match (one_arg (), expected) with
        | Some arg, Some t ->
            let arg_ok =
              match name with
              | "int_cast" -> T.is_numeric arg.ety && T.is_numeric t
              | "truncate" -> T.is_int arg.ety && T.is_int t
              | _ -> (
                  (* @bit_cast requires equal size where both are
                     primitive; aggregate sizes are checked by layout. *)
                  match (prim_bits arg.ety, prim_bits t) with
                  | Some a, Some b -> a = b
                  | _ -> true)
            in
            if not arg_ok then
              error ctx "E0318" span
                ("@" ^ name ^ " cannot convert "
                ^ Hir_pp.ty_to_string arg.ety
                ^ " to " ^ Hir_pp.ty_to_string t);
            if name = "bit_cast" then (
              let size ty =
                Option.map fst (Typeck_layout.size_align_of_ty ctx ty)
              in
              (match (size arg.ety, size t) with
              | Some a, Some b when a <> b ->
                  error ctx "E0318" span
                    (Printf.sprintf
                       "@bit_cast requires same-size types, got %s (%d \
                        bytes)                         and %s (%d bytes)"
                       (Hir_pp.ty_to_string arg.ety)
                       a (Hir_pp.ty_to_string t) b)
              | _ -> ());
              if ctx.unsafe_depth = 0 then
                let verdicts =
                  [
                    Typeck_mem_gate.any_bits_valid ctx arg.ety;
                    Typeck_mem_gate.any_bits_valid ctx t;
                    Typeck_mem_gate.no_padding ctx arg.ety;
                    Typeck_mem_gate.no_padding ctx t;
                  ]
                in
                if
                  List.exists
                    (function
                      | Typeck_mem_gate.Invalid _ -> true
                      | Typeck_mem_gate.Valid | Typeck_mem_gate.Unknown -> false)
                    verdicts
                  || size arg.ety = None
                  || size t = None
                then
                  error ctx "E0400" span
                    "@bit_cast in safe code requires same-size types \
                     where                      every bit pattern is valid and \
                     neither type has padding.                      Wrap it in \
                     `unsafe` to assert the forged value is valid");
            t
        | Some _, None ->
            error ctx "E0318" span
              ("@" ^ name
             ^ " needs an expected target type (annotation or return type)");
            Hir.Ty_invalid
        | None, _ -> Hir.Ty_invalid)
    | "ptr_cast" -> (
        if ctx.unsafe_depth = 0 then
          error ctx "E0400" span "@ptr_cast requires an unsafe block";
        match (one_arg (), expected) with
        | Some arg, Some t ->
            let is_ptr = function
              | Hir.Ty_pointer _ | Hir.Ty_many_pointer _
              | Hir.Ty_sentinel_pointer _ ->
                  true
              | _ -> false
            in
            if
              not
                ((is_ptr arg.ety || T.is_int arg.ety)
                && (is_ptr t || T.is_int t))
            then
              error ctx "E0318" span
                ("@ptr_cast converts between pointers and integers, got "
                ^ Hir_pp.ty_to_string arg.ety
                ^ " to " ^ Hir_pp.ty_to_string t);
            t
        | Some _, None ->
            error ctx "E0318" span
              "@ptr_cast needs an expected target type (annotation or return \
               type)";
            Hir.Ty_invalid
        | None, _ -> Hir.Ty_invalid)
    | "sqrt" | "fabs" | "ceil" | "floor" | "trunc" | "rint" | "fma" ->
        Typeck_ops_float.check ctx span name hargs
    | "byte_swap" | "clz" | "ctz" | "pop_count" -> (
        match one_arg () with
        | Some arg when T.is_int arg.ety ->
            (match (name, arg.ety) with
            | "byte_swap", Hir.Ty_int (Hir.I8 | Hir.U8) ->
                error ctx "E0318" span
                  "@byte_swap requires an integer of at least 16 bits"
            | _ -> ());
            arg.ety
        | Some _ ->
            error ctx "E0318" span ("@" ^ name ^ " takes one integer argument");
            Hir.Ty_invalid
        | None -> Hir.Ty_invalid)
    | "rotate_left" | "rotate_right" -> (
        match hargs with
        | [ a; _ ] when T.is_int a.ety -> a.ety
        | _ ->
            arity_error 2;
            Hir.Ty_invalid)
    | "align_cast" -> (
        if ctx.unsafe_depth = 0 then
          error ctx "E0400" span "@align_cast requires an unsafe block";
        match (one_arg (), expected) with
        | Some _, Some t -> t
        | Some arg, None -> arg.ety
        | None, _ -> Hir.Ty_invalid)
    | "const_cast" -> (
        match one_arg () with
        | Some arg -> (
            let stripped, changed, blocked =
              Typeck_ops_const_cast.strip ctx arg.ety
            in
            match blocked with
            | Some reason ->
                error ctx "E0318" span reason;
                stripped
            | None -> (
                if changed && ctx.unsafe_depth = 0 then
                  error ctx "E0400" span
                    ("@const_cast of "
                    ^ Hir_pp.ty_to_string arg.ety
                    ^ " requires an unsafe block: the result, "
                    ^ Hir_pp.ty_to_string stripped
                    ^ ", can write through storage that was read-only. Wrap it \
                       in `unsafe { ... }` only when you know the underlying \
                       storage really is writable");
                match expected with
                | Some t
                  when (not (T.ty_equal stripped t))
                       && not (T.assignable ctx stripped t) ->
                    error ctx "E0318" span
                      ("@const_cast gives "
                      ^ Hir_pp.ty_to_string stripped
                      ^ ", which does not match the expected "
                      ^ Hir_pp.ty_to_string t
                      ^ ". @const_cast only removes constness; it does not \
                         convert between types");
                    (* The program is already erroneous; reporting the
                       expected type keeps the binding check from
                       repeating the same mismatch. *)
                    t
                | _ -> stripped))
        | None -> Hir.Ty_invalid)
    | "unaligned_load" -> (
        if ctx.unsafe_depth = 0 then
          error ctx "E0400" span
            (match hargs with
            | [ { ety = Hir.Ty_pointer (Hir.Ty_vec _ as vty); _ } ]
            | [ { ety = Hir.Ty_many_pointer (Hir.Ty_vec _ as vty); _ } ] ->
                "@unaligned_load of a " ^ Hir_pp.ty_to_string vty
                ^ " requires an unsafe block. In safe code, load from a slice \
                   with @vec_load(" ^ Hir_pp.ty_to_string vty ^ ", xs, offset)"
            | _ -> "@unaligned_load requires an unsafe block");
        match one_arg () with
        | Some arg -> (
            match arg.ety with
            | Hir.Ty_pointer inner | Hir.Ty_many_pointer inner -> inner
            | _ ->
                error ctx "E0318" span "@unaligned_load takes a pointer";
                Hir.Ty_invalid)
        | None -> Hir.Ty_invalid)
    | "unaligned_store" -> (
        if ctx.unsafe_depth = 0 then
          error ctx "E0400" span
            (match hargs with
            | { ety = Hir.Ty_pointer (Hir.Ty_vec _); _ } :: _
            | { ety = Hir.Ty_many_pointer (Hir.Ty_vec _); _ } :: _ ->
                "@unaligned_store of a vector requires an unsafe block. In \
                 safe code, store to a slice with @vec_store(xs, offset, v)"
            | _ -> "@unaligned_store requires an unsafe block");
        match hargs with
        | [ _; _ ] -> Hir.Ty_void
        | _ ->
            arity_error 2;
            Hir.Ty_invalid)
    | "unchecked_index" -> (
        if ctx.unsafe_depth = 0 then
          error ctx "E0400" span "@unchecked_index requires an unsafe block";
        match hargs with
        | [ base; _ ] -> (
            match base.ety with
            | Hir.Ty_slice (inner, _) | Hir.Ty_array (_, inner) -> inner
            | Hir.Ty_str -> Hir.Ty_int Hir.U8
            | _ -> Hir.Ty_invalid)
        | _ ->
            arity_error 2;
            Hir.Ty_invalid)
    | "drop_value" | "zero_if_must_consume" ->
        if ctx.unsafe_depth = 0 then
          error ctx "E0400" span ("@" ^ name ^ " requires an unsafe block");
        Hir.Ty_void
    | "vec_load" | "vec_store" | "shuffle" | "select" | "reduce_add"
    | "reduce_mul" | "reduce_min" | "reduce_max" | "reduce_and" | "reduce_or"
    | "reduce_xor" -> (
        match vec_result with Some (t, _, _) -> t | None -> Hir.Ty_invalid)
    | "splat" -> (
        match (ty_arg, hargs) with
        | Some (Hir.Ty_vec (lane, _) as vty), [ arg ] ->
            check_assignable ctx arg.espan arg.ety lane "@splat lane";
            vty
        | _ ->
            error ctx "E0318" span
              "@splat takes a vector type and a lane value, for example \
               @splat(vec(i32, 4), 7)";
            Hir.Ty_invalid)
    | "frozen_size" -> Hir.Ty_int Hir.I64
    | "frozen_copy" -> Hir.Ty_void
    | "volatile_load" -> (
        (if ctx.unsafe_depth = 0 then
           match hargs with
           | [ { ety = Hir.Ty_pointer (Hir.Ty_vec _ as vty); _ } ]
           | [ { ety = Hir.Ty_many_pointer (Hir.Ty_vec _ as vty); _ } ] ->
               error ctx "E0400" span
                 ("@volatile_load of a " ^ Hir_pp.ty_to_string vty
                ^ " requires an unsafe block. In safe code, load from a slice \
                   with @vec_load(" ^ Hir_pp.ty_to_string vty ^ ", xs, offset)"
                 )
           | _ -> ());
        match one_arg () with
        | Some arg -> (
            match arg.ety with
            | Hir.Ty_pointer inner | Hir.Ty_many_pointer inner -> inner
            | _ ->
                error ctx "E0318" span "@volatile_load takes a pointer";
                Hir.Ty_invalid)
        | None -> Hir.Ty_invalid)
    | "volatile_store" -> (
        (if ctx.unsafe_depth = 0 then
           match hargs with
           | { ety = Hir.Ty_pointer (Hir.Ty_vec _); _ } :: _
           | { ety = Hir.Ty_many_pointer (Hir.Ty_vec _); _ } :: _ ->
               error ctx "E0400" span
                 "@volatile_store of a vector requires an unsafe block. In \
                  safe code, store to a slice with @vec_store(xs, offset, v)"
           | _ -> ());
        match hargs with
        | [ ptr; value ] ->
            (match ptr.ety with
            | Hir.Ty_pointer inner | Hir.Ty_many_pointer inner ->
                if not (T.assignable ctx value.ety inner) then
                  error ctx "E0318" span
                    ("@volatile_store value type "
                    ^ Hir_pp.ty_to_string value.ety
                    ^ " does not match pointee " ^ Hir_pp.ty_to_string inner)
            | _ ->
                error ctx "E0318" span
                  "@volatile_store takes a pointer and a value");
            Hir.Ty_void
        | _ ->
            arity_error 2;
            Hir.Ty_invalid)
    | _ ->
        error ctx "E0318" span
          ("unknown intrinsic `@" ^ name ^ "`; the intrinsic set is closed");
        Hir.Ty_invalid
  in
  let ty_arg =
    match (name, hargs) with
    | "variant_of", [ arg ] -> Some arg.ety
    | _ -> ty_arg
  in
  (* The validity intrinsics are decided here, where the type is
     known; the answer rides in the field slot so MIR lowering is a
     plain bool constant. *)
  let field =
    match (name, ty_arg) with
    | ("is_zero_valid" | "is_any_bits_valid"), Some t ->
        Some
          (if Typeck_mem_gate.intrinsic_value ctx name t then "true"
           else "false")
    | _ -> field
  in
  let hargs =
    match (is_error_result, args, hargs) with
    | Some _, [ arg ], [ harg ] -> (
        match Typeck_narrow.declared_place_of ctx env arg with
        | Some (_, declared, _) -> [ { harg with Hir.ety = declared } ]
        | None -> hargs)
    | _ -> hargs
  in
  let field, hargs =
    match vec_result with
    | Some (_, vec_field, vec_hargs) -> (vec_field, vec_hargs)
    | None -> (field, hargs)
  in
  let result_desc =
    match (name_of_result, type_eq_result) with
    | Some n, _ -> Hir.Expr_literal (Hir.Lit_string, "\"" ^ n ^ "\"")
    | None, Some value -> Hir.Expr_literal (Hir.Lit_bool, string_of_bool value)
    | None, None -> Hir.Expr_intrinsic (name, ty_arg, field, hargs)
  in
  mk ty result_desc span
