open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

type check_expr_fn =
  ctx -> Name_res.env -> expected:Hir.ty option -> Ast.expr -> Hir.expr

let mk ety edesc espan : Hir.expr = { Hir.ety; edesc; espan }
let invalid span = mk Hir.Ty_invalid Hir.Expr_invalid span

let literal_kind = function
  | Ast.Lit_int -> Hir.Lit_int
  | Ast.Lit_float -> Hir.Lit_float
  | Ast.Lit_string -> Hir.Lit_string
  | Ast.Lit_raw_string -> Hir.Lit_raw_string
  | Ast.Lit_fenced_string -> Hir.Lit_fenced_string
  | Ast.Lit_char -> Hir.Lit_char
  | Ast.Lit_bool -> Hir.Lit_bool

let check_assignable ctx span src dst what =
  if not (T.assignable ctx src dst) then
    let expected_s, found_s = Hir_pp.mismatch_pair dst src in
    let message =
      match (src, dst) with
      | ( Hir.Ty_null,
          (Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _)
        ) ->
          what ^ ": `null` cannot be used as a value of type " ^ expected_s
          ^ ": `null` is only the absent case of an optional type. For a \
             pointer that may be absent, use `?" ^ expected_s ^ "` instead of `"
          ^ expected_s ^ "`"
      | Hir.Ty_error_union _, Hir.Ty_void ->
          what ^ ": this value can be an error (" ^ found_s
          ^ "), so it cannot be used where `void` is expected. Handle the \
             error with `switch`, propagate it with `?` from a function that \
             returns `" ^ found_s ^ "`, or change the return type to `"
          ^ found_s ^ "`"
      | Hir.Ty_void, _ ->
          what ^ ": expected " ^ expected_s
          ^ ", found `void`. `void` means no value; return a real " ^ expected_s
          ^ " value, or change the declared type to `void`"
      | _, Hir.Ty_void ->
          what ^ ": expected `void` (no value), found " ^ found_s
          ^ ". If the value is not needed, drop it; otherwise change the \
             declared type to `" ^ found_s ^ "`"
      | ( (Hir.Ty_int _ | Hir.Ty_float _ | Hir.Ty_char),
          (Hir.Ty_int _ | Hir.Ty_float _ | Hir.Ty_char) ) ->
          what ^ ": expected " ^ expected_s ^ ", found " ^ found_s
          ^ ". VA does not convert types automatically; convert explicitly, \
             for example `" ^ Hir_pp.ty_to_string dst
          ^ "(value)`, if that is what you meant"
      | _ ->
          what ^ ": expected " ^ expected_s ^ ", found " ^ found_s
          ^ ". These are different types and VA does not convert between them \
             automatically"
    in
    error ctx "E0300" span message

(* A place reached by unwrapping an optional with [.?]. VA has no
   pointers into optionals: assigning [null] would invalidate such a
   pointer, so address-of and pointer-receiver methods reject these
   places. Absence for pointers is [?*T]; unwrapping it gives a [*T]
   value, not a pointer into the optional. *)
let rec through_optional (e : Ast.expr) =
  match e.Ast.edesc with
  | Ast.Expr_unwrap_optional _ -> true
  | Ast.Expr_field (base, _)
  | Ast.Expr_index (base, _)
  | Ast.Expr_tuple_index (base, _)
  | Ast.Expr_unary (Ast.Deref, base) ->
      through_optional base
  | _ -> false

let error_pointer_into_optional ctx span =
  error ctx "E0305" span
    "cannot take the address of an optional payload: VA has no pointers into \
     optionals, because assigning `null` would leave the pointer dangling. \
     Copy the value out first, for example `var value = maybe.?` and take \
     `&value`, or store a pointer in the optional itself as `?*T` and unwrap \
     it to a `*T`"

(* A place inside a union, error-union, or optional payload, reached by
   narrowing: [&u.inner] where [u : Big | E] is narrowed to [Big]. The
   pointer would alias payload storage that assigning another variant
   invalidates, and safe field access through it would read the stale
   payload. VA has no pointers into unions either; copy the payload out
   first. [root_counts] is for pointer-receiver methods, where the
   receiver itself is the payload place; a plain [&u] is a pointer to
   the whole union and stays allowed. Returns the union kind for the
   diagnostic. *)
type place_segment = Seg_field of string | Seg_index of int option | Seg_deref

let union_payload_place ctx env ~root_counts (e : Ast.expr) =
  let rec segments acc (e : Ast.expr) =
    match e.Ast.edesc with
    | Ast.Expr_name [ id ] -> Some (id.Ast.name, acc)
    | Ast.Expr_field (base, id) -> segments (Seg_field id.Ast.name :: acc) base
    | Ast.Expr_index (base, _) -> segments (Seg_index None :: acc) base
    | Ast.Expr_tuple_index (base, n) ->
        segments (Seg_index (int_of_string_opt n) :: acc) base
    | Ast.Expr_unary (Ast.Deref, base) -> segments (Seg_deref :: acc) base
    | _ -> None
  in
  match segments [] e with
  | None -> None
  | Some (root, segs) -> (
      match Name_res.lookup env root with
      | None -> None
      | Some sym ->
          let kind_of = function
            | Hir.Ty_error_union _ -> Some "error union"
            | Hir.Ty_union _ -> Some "union"
            | Hir.Ty_optional _ -> Some "optional"
            | _ -> None
          in
          let rec walk ty = function
            | [] -> if root_counts then kind_of ty else None
            | seg :: rest -> (
                match kind_of ty with
                | Some kind -> Some kind
                | None -> (
                    let next =
                      match (seg, ty) with
                      | Seg_field name, Hir.Ty_record fields ->
                          Option.map
                            (fun (_, t, _) -> t)
                            (List.find_opt (fun (n, _, _) -> n = name) fields)
                      | Seg_field name, Hir.Ty_named path -> (
                          match T.struct_fields ctx path with
                          | Some fields ->
                              Option.map
                                (fun (f : Hir.field) -> f.Hir.fty)
                                (List.find_opt
                                   (fun (f : Hir.field) -> f.Hir.fname = name)
                                   fields)
                          | None -> None)
                      | Seg_index None, Hir.Ty_slice (elem, _) -> Some elem
                      | Seg_index None, Hir.Ty_array (_, elem) -> Some elem
                      | Seg_index (Some n), Hir.Ty_tuple members ->
                          List.nth_opt members n
                      | Seg_deref, Hir.Ty_pointer inner -> Some inner
                      | Seg_deref, Hir.Ty_many_pointer inner -> Some inner
                      | Seg_deref, Hir.Ty_sentinel_pointer (_, inner) ->
                          Some inner
                      | _ -> None
                    in
                    match next with Some ty' -> walk ty' rest | None -> None))
          in
          walk sym.Name_res.sty segs)

let error_pointer_into_union ctx span kind =
  error ctx "E0305" span
    ("cannot take the address of a " ^ kind
   ^ " payload: VA has no pointers into unions, because assigning another \
      variant would leave the pointer reading stale payload storage. Copy the \
      value out first, for example `var value = u` after checking which \
      variant it holds, and take `&value`")

let path_names path = List.map (fun (id : Ast.ident) -> id.name) path
let builtin_variants = Hir.builtin_variant_names
let builtin_type_names = Typeck_stdlib.builtin_type_names

let edit_distance a b =
  let la = String.length a and lb = String.length b in
  let prev = Array.init (lb + 1) (fun j -> j) in
  for i = 1 to la do
    let cur = Array.make (lb + 1) i in
    for j = 1 to lb do
      let cost = if a.[i - 1] = b.[j - 1] then 0 else 1 in
      cur.(j) <- min (min (prev.(j) + 1) (cur.(j - 1) + 1)) (prev.(j - 1) + cost)
    done;
    Array.blit cur 0 prev 0 (lb + 1)
  done;
  prev.(lb)

let suggestion env name =
  let candidates =
    Name_res.in_scope_names env @ [ "panic"; "assert"; "debug_assert" ]
  in
  let best =
    List.fold_left
      (fun acc cand ->
        let d = edit_distance name cand in
        match acc with Some (_, bd) when bd <= d -> acc | _ -> Some (cand, d))
      None candidates
  in
  match best with
  | Some (cand, d) when d <= 2 && cand <> name ->
      ". Did you mean `" ^ cand ^ "`?"
  | _ -> ". Check the spelling, or declare it before this point"

let rec root_decl env (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_name [ id ] -> (
      match Name_res.lookup env id.name with
      | Some sym -> Some sym.sdecl
      | None -> None)
  | Ast.Expr_field (base, _)
  | Ast.Expr_index (base, _)
  | Ast.Expr_slice (base, _, _, _)
  | Ast.Expr_tuple_index (base, _) ->
      root_decl env base
  | _ -> None
