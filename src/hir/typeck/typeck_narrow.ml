open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

(* Flow narrowing recognizer: which places a condition proves, on each
   side. One recognizer for if/else, while, early exit, &&/|| right
   sides, and [const ok = <check>] aliases, so every check form narrows
   the same way (TypeScript-style flow typing):
   - @is_error(x) / !@is_error(x)
   - x is T
   - x == null / x != null on ?T (and unions containing null)
   - v.kind == "a" discriminant literal fields on untagged unions
   - c == Color.Red / c != .Red variant equality (excluded variants,
     so a later switch need not cover cases flow already ruled out)
   - a user guard call #[narrows(param, Type)]
   - a const bool alias of any of the above
   - && (then side) and || (else side) composition *)

let rec remaining_ty declared member =
  match declared with
  | Hir.Ty_union members -> (
      match List.filter (fun m -> not (T.ty_equal m member)) members with
      | [] -> declared
      | [ single ] -> single
      | rest -> Hir.Ty_union rest)
  | Hir.Ty_error_union (success, set) ->
      if T.ty_equal member success then
        match set with [ single ] -> Hir.Ty_named single | _ -> Hir.Ty_error
      else if List.exists (fun e -> T.ty_equal member (Hir.Ty_named e)) set then
        success
      else
        (* Removing a member of the success side keeps the errors:
           [?i32 | E] minus null is [i32 | E], not [?i32]. *)
        let success' = remaining_ty success member in
        if T.ty_equal success' success then declared
        else Hir.Ty_error_union (success', set)
  | Hir.Ty_optional inner ->
      if member = Hir.Ty_null then inner
      else
        let inner' = remaining_ty inner member in
        if T.ty_equal inner' inner then declared else Hir.Ty_optional inner'
  | _ -> declared

(* Chained checks intersect: a second check on an already-narrowed
   place starts from the narrowed type, not the declared one, so
   [?i32 | E] minus null minus error is [i32]. *)
let current_ty ctx key span declared =
  match declared with
  | Hir.Ty_optional (Hir.Ty_optional _) ->
      (* [??T] narrowed to [?T]: the next check still talks about the
         outer optional (identity [.?] semantics), so keep declared. *)
      declared
  | _ -> (
      match
        List.find_opt
          (fun (name, _, valid, nspan) -> name = key && nspan = span && !valid)
          ctx.narrowing
      with
      | Some (_, ty, _, _) -> ty
      | None -> declared)

(* The place a check talks about: a name, or one field of a name.
   [declared_place_of] gives the declared type; [place_of] gives the
   type after any narrowing already in force. *)
let declared_place_of ctx env (e : Ast.expr) =
  match e.Ast.edesc with
  | Ast.Expr_name [ id ] -> (
      match Name_res.lookup env id.name with
      | Some sym -> Some (id.name, sym.Name_res.sty, sym.Name_res.sspan)
      | None -> None)
  | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, field) -> (
      match Name_res.lookup env id.name with
      | Some sym -> (
          let fields =
            match sym.Name_res.sty with
            | Hir.Ty_record fields ->
                List.map (fun (n, ty, _) -> (n, ty)) fields
            | Hir.Ty_named path -> (
                match T.struct_fields ctx path with
                | Some fields ->
                    List.map
                      (fun (f : Hir.field) -> (f.Hir.fname, f.Hir.fty))
                      fields
                | None -> [])
            | Hir.Ty_union members ->
                (* Common field of an untagged union. *)
                let per_member =
                  List.map
                    (fun m ->
                      match m with
                      | Hir.Ty_named path -> (
                          match T.struct_fields ctx path with
                          | Some fields ->
                              List.find_opt
                                (fun (f : Hir.field) ->
                                  f.Hir.fname = field.name)
                                fields
                              |> Option.map (fun (f : Hir.field) -> f.Hir.fty)
                          | None -> None)
                      | Hir.Ty_record fields ->
                          List.find_map
                            (fun (n, ty, _) ->
                              if n = field.name then Some ty else None)
                            fields
                      | _ -> None)
                    members
                in
                if List.for_all Option.is_some per_member then
                  let tys = List.filter_map Fun.id per_member in
                  let dedup =
                    List.fold_left
                      (fun acc t ->
                        if List.exists (T.ty_equal t) acc then acc else t :: acc)
                      [] tys
                  in
                  [
                    ( field.name,
                      match dedup with
                      | [ single ] -> single
                      | many -> Hir.Ty_union (List.rev many) );
                  ]
                else []
            | _ -> []
          in
          match List.assoc_opt field.name fields with
          | Some ty ->
              let key = id.name ^ "." ^ field.name in
              Some (key, ty, sym.Name_res.sspan)
          | None -> None)
      | None -> None)
  | _ -> None

let place_of ctx env e =
  match declared_place_of ctx env e with
  | Some (key, declared, span) ->
      Some (key, current_ty ctx key span declared, span)
  | None -> None

(* A redundant [@is_error] on a place already narrowed past the error
   (or onto it) has a known answer: [assert(!@is_error(v))] followed
   by a defensive [if @is_error(v)] is false, not an error about the
   narrowed success type. Only a place whose declared type is an
   error union qualifies; a plain non-union value still errors. *)
let is_error_known ctx env e =
  match declared_place_of ctx env e with
  | Some (key, Hir.Ty_error_union (_, set), span) -> (
      let narrowed =
        List.find_opt
          (fun (name, _, valid, nspan) -> name = key && nspan = span && !valid)
          ctx.narrowing
      in
      match narrowed with
      | None -> None
      | Some (_, ty, _, _) -> (
          let rec contains_error = function
            | Hir.Ty_error -> true
            | Hir.Ty_named path -> List.mem path set
            | Hir.Ty_error_union _ -> true
            | Hir.Ty_optional inner -> contains_error inner
            | Hir.Ty_union members -> List.exists contains_error members
            | _ -> false
          in
          if not (contains_error ty) then Some false
          else
            match ty with
            | Hir.Ty_error -> Some true
            | Hir.Ty_named path when List.mem path set -> Some true
            | _ -> None))
  | _ -> None

(* Same for a redundant null check: [assert(v != null)] followed by
   [if v != null] is true, not an error about the narrowed type. *)
let is_null_known ctx env e =
  let rec contains_null = function
    | Hir.Ty_null -> true
    | Hir.Ty_optional _ -> true
    | Hir.Ty_union members -> List.exists contains_null members
    | Hir.Ty_error_union (success, _) -> contains_null success
    | _ -> false
  in
  match declared_place_of ctx env e with
  | Some (key, declared, span) when contains_null declared -> (
      match
        List.find_opt
          (fun (name, _, valid, nspan) -> name = key && nspan = span && !valid)
          ctx.narrowing
      with
      | None -> None
      | Some (_, ty, _, _) ->
          if ty = Hir.Ty_null then Some true
          else if not (contains_null ty) then Some false
          else None)
  | _ -> None

let fact place declared member =
  let key, _, span = place in
  (key, Some member, Some (remaining_ty declared member), span, [], [])

(* Variants of the enum (or bool) a place can still be, for switch
   exhaustiveness: [None] when the place type has no fixed case set. *)
let case_names ctx ty =
  match ty with
  | Hir.Ty_bool -> Some [ "true"; "false" ]
  | Hir.Ty_named path -> (
      match T.enum_variants ctx path with
      | Some (_, variants) -> Some (List.map (fun v -> v.Hir.vname) variants)
      | None -> (
          match Hir.builtin_variant_names path with
          | Some names -> Some names
          | None -> None))
  | _ -> None

(* [c == Color.Red]: the then side is Red (every other variant is
   excluded), the else side excludes Red. That is what lets
   [if c == Color.Red { return } switch c { case Color.Green .. }]
   be exhaustive without repeating Red. *)
let variant_fact ctx env op a b =
  let variant_of (e : Ast.expr) =
    match e.Ast.edesc with
    | Ast.Expr_name path -> (
        match List.rev path with
        | last :: _ :: _ -> Some last.Ast.name
        | _ -> None)
    | Ast.Expr_field (_, field) -> Some field.Ast.name
    | Ast.Expr_dot_shorthand id -> Some id.Ast.name
    | Ast.Expr_literal lit
      when lit.Ast.lkind = Ast.Lit_bool -> Some lit.Ast.ltext
    | _ -> None
  in
  let attempt place_expr variant_expr =
    match (place_of ctx env place_expr, variant_of variant_expr) with
    | Some (key, declared, span), Some variant -> (
        match case_names ctx declared with
        | Some names when List.mem variant names ->
            let others = List.filter (fun n -> n <> variant) names in
            let f = (key, None, None, span, others, [ variant ]) in
            if op = Ast.Eq then [ f ]
            else
              let key, tt, et, span, tx, ex = f in
              [ (key, et, tt, span, ex, tx) ]
        | _ -> [])
    | _ -> []
  in
  match attempt a b with [] -> attempt b a | facts -> facts

let rec facts_of ctx env (cond : Ast.expr) : narrowing_fact list =
  match cond.Ast.edesc with
  | Ast.Expr_unary (Ast.Not, inner) ->
      List.map
        (fun (name, then_ty, else_ty, span, then_ex, else_ex) ->
          (name, else_ty, then_ty, span, else_ex, then_ex))
        (facts_of ctx env inner)
  | Ast.Expr_binary (Ast.And, a, b) ->
      (* Then side: both hold. Else side proves neither alone. *)
      List.map
        (fun (name, then_ty, _, span, then_ex, _) ->
          (name, then_ty, None, span, then_ex, []))
        (facts_of ctx env a @ facts_of ctx env b)
  | Ast.Expr_binary (Ast.Or, a, b) ->
      List.map
        (fun (name, _, else_ty, span, _, else_ex) ->
          (name, None, else_ty, span, [], else_ex))
        (facts_of ctx env a @ facts_of ctx env b)
  | Ast.Expr_name [ id ] -> (
      (* const ok = <check> *)
      match Name_res.lookup env id.name with
      | Some sym ->
          List.find_map
            (fun (name, span, facts, valid) ->
              if name = id.name && span = sym.Name_res.sspan && !valid then
                Some facts
              else None)
            ctx.guard_aliases
          |> Option.value ~default:[]
      | None -> [])
  | Ast.Expr_intrinsic ({ Ast.name = "is_error"; _ }, [ arg ]) -> (
      (* Declared type, intersected with narrowing already in force:
         a redundant check after [assert(!@is_error(v))] still proves
         the success side, and a check after a null exclusion keeps
         that exclusion on the success side. *)
      match declared_place_of ctx env arg with
      | Some (key, declared, span) -> (
          match declared with
          | Hir.Ty_error_union (_success, set) ->
              let err_ty =
                match set with
                | [ single ] -> Hir.Ty_named single
                | _ -> Hir.Ty_error
              in
              let current = current_ty ctx key span declared in
              let else_ty =
                match current with
                | Hir.Ty_error_union (cur_success, _) -> cur_success
                | _ -> current
              in
              [ (key, Some err_ty, Some else_ty, span, [], []) ]
          | _ -> [])
      | None -> [])
  | Ast.Expr_binary
      (Ast.Is_type, arg, { Ast.edesc = Ast.Expr_type member_ast; _ }) -> (
      match place_of ctx env arg with
      | Some ((_, declared, _) as place) ->
          [ fact place declared (T.resolve_ty ctx member_ast) ]
      | None -> [])
  | Ast.Expr_binary (((Ast.Eq | Ast.Not_eq) as op), a, b) -> (
      let null_side x y =
        match (x.Ast.edesc, y.Ast.edesc) with
        | _, Ast.Expr_null -> Some x
        | Ast.Expr_null, _ -> Some y
        | _ -> None
      in
      match null_side a b with
      | Some arg -> (
          match declared_place_of ctx env arg with
          | Some (key, declared, span) -> (
              match declared with
              | Hir.Ty_optional _ | Hir.Ty_union _ | Hir.Ty_error_union _ ->
                  let current = current_ty ctx key span declared in
                  let f =
                    ( key,
                      Some Hir.Ty_null,
                      Some (remaining_ty current Hir.Ty_null),
                      span,
                      [],
                      [] )
                  in
                  if op = Ast.Eq then [ f ]
                  else
                    let name, then_ty, else_ty, span, tx, ex = f in
                    [ (name, else_ty, then_ty, span, ex, tx) ]
              | _ -> [])
          | None -> [])
      | None -> (
          match variant_fact ctx env op a b with
          | [] -> discriminant ctx env op a b
          | facts -> facts))
  | Ast.Expr_call (callee, args) -> guard_call ctx env callee args
  | _ -> []

(* v.kind == "a" where each union member's [kind] field has a distinct
   literal type: the comparison selects the member. *)
and discriminant ctx env op a b =
  let sides =
    match (a.Ast.edesc, b.Ast.edesc) with
    | ( Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, field),
        Ast.Expr_literal lit ) ->
        Some (id, field, lit)
    | ( Ast.Expr_literal lit,
        Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, field) ) ->
        Some (id, field, lit)
    | _ -> None
  in
  match sides with
  | None -> []
  | Some (id, field, lit) -> (
      match Name_res.lookup env id.name with
      | Some sym -> (
          match sym.Name_res.sty with
          | Hir.Ty_union members -> (
              let member_with_literal =
                List.find_opt
                  (fun m ->
                    let fields =
                      match m with
                      | Hir.Ty_named path -> T.struct_fields ctx path
                      | Hir.Ty_record fields ->
                          Some
                            (List.map
                               (fun (n, ty, opt) ->
                                 {
                                   Hir.fname = n;
                                   fvis = Hir.Pub;
                                   fty = ty;
                                   foptional = opt;
                                   fspan = cond_span lit;
                                 })
                               fields)
                      | _ -> None
                    in
                    match fields with
                    | Some fields ->
                        List.exists
                          (fun (f : Hir.field) ->
                            f.Hir.fname = field.name
                            && f.Hir.fty = Hir.Ty_literal lit.Ast.ltext)
                          fields
                    | None -> false)
                  members
              in
              match member_with_literal with
              | Some member ->
                  let place = (id.name, sym.Name_res.sty, sym.Name_res.sspan) in
                  let f = fact place sym.Name_res.sty member in
                  if op = Ast.Eq then [ f ]
                  else
                    let name, then_ty, else_ty, span, tx, ex = f in
                    [ (name, else_ty, then_ty, span, ex, tx) ]
              | None -> [])
          | _ -> [])
      | None -> [])

and cond_span lit = lit.Ast.lspan

and guard_call ctx env callee (args : Ast.arg list) =
  let guard =
    match callee.Ast.edesc with
    | Ast.Expr_name [ id ] ->
        List.find_map
          (fun (name, idx, ty) ->
            if name = id.name then Some (idx, ty) else None)
          ctx.guards
    | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ m ]; _ }, member) -> (
        let module_name =
          match List.assoc_opt m.name ctx.import_aliases with
          | Some canonical -> canonical
          | None -> m.name
        in
        match List.assoc_opt module_name ctx.user_modules with
        | Some members ->
            List.find_map
              (fun (mem : Hir.member) ->
                if mem.Hir.mem_name = member.name then mem.Hir.mem_guard
                else None)
              members
        | None -> None)
    | _ -> None
  in
  match guard with
  | Some (idx, narrowed) -> (
      match List.nth_opt args idx with
      | Some (arg : Ast.arg) -> (
          match place_of ctx env arg.Ast.arg_expr with
          | Some ((_, declared, _) as place) -> [ fact place declared narrowed ]
          | None -> [])
      | None -> [])
  | None -> []

(* Intersection of two narrowed types for the same place: facts from
   one combined condition are computed independently, so
   [!@is_error(v) && v != null] on [?i32 | E] yields [?i32] and
   [i32 | E]; only their intersection, [i32], is the flow type.
   Unknown pairs keep the newer fact, which is sound, just wider. *)
let rec intersect a b =
  if T.ty_equal a b then a
  else
    match (a, b) with
    | Hir.Ty_error_union (success, _), t
      when t <> Hir.Ty_error
           && (match t with Hir.Ty_named _ -> false | _ -> true) ->
        intersect success t
    | t, Hir.Ty_error_union (success, _)
      when t <> Hir.Ty_error
           && (match t with Hir.Ty_named _ -> false | _ -> true) ->
        intersect t success
    | Hir.Ty_optional inner, t when t <> Hir.Ty_null -> intersect inner t
    | t, Hir.Ty_optional inner when t <> Hir.Ty_null -> intersect t inner
    | Hir.Ty_union members, t -> (
        match
          List.filter_map
            (fun m ->
              if T.ty_equal m t then Some m
              else
                let i = intersect m t in
                if T.ty_equal i m || T.ty_equal i t then Some i else None)
            members
        with
        | [ single ] -> single
        | [] -> b
        | many -> Hir.Ty_union many)
    | t, Hir.Ty_union _ -> intersect b t
    | _ -> b

let apply ctx facts ~then_side =
  List.fold_left
    (fun ctx (name, then_ty, else_ty, span, then_ex, else_ex) ->
      let ctx =
        match if then_side then then_ty else else_ty with
        | Some ty ->
            let ty =
              match
                List.find_opt
                  (fun (n, _, valid, nspan) ->
                    n = name && nspan = span && !valid)
                  ctx.narrowing
              with
              | Some (_, existing, _, _) -> intersect existing ty
              | None -> ty
            in
            { ctx with narrowing = (name, ty, ref true, span) :: ctx.narrowing }
        | None -> ctx
      in
      let excluded = if then_side then then_ex else else_ex in
      {
        ctx with
        excluded_variants =
          List.map (fun v -> (name, v, ref true, span)) excluded
          @ ctx.excluded_variants;
      })
    ctx facts

(* Variants flow has ruled out for this exact place and binding. *)
let excluded_for ctx key span =
  List.filter_map
    (fun (n, v, valid, nspan) ->
      if n = key && nspan = span && !valid then Some v else None)
    ctx.excluded_variants
