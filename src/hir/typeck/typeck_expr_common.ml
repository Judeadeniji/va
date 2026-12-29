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

let path_names path = List.map (fun (id : Ast.ident) -> id.name) path

(* The closed [builtin] enum surface. Variant order is the runtime
   tag order, so append new variants only at the end of a list whose
   order is not already fixed by the language definition. *)
let builtin_variants = function
  | [ "builtin"; "Os" ] ->
      Some [ "linux"; "macos"; "windows"; "freebsd"; "wasi"; "freestanding" ]
  | [ "builtin"; "Arch" ] ->
      Some [ "x86_64"; "aarch64"; "riscv64"; "x86"; "arm"; "wasm32" ]
  | [ "builtin"; "Abi" ] -> Some [ "gnu"; "musl"; "msvc"; "none" ]
  | [ "builtin"; "Endian" ] -> Some [ "little"; "big" ]
  | [ "builtin"; "Optimize" ] ->
      Some [ "debug"; "release_safe"; "release_fast"; "release_small" ]
  | _ -> None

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
    Name_res.in_scope_names env
    @ [ "panic"; "assert"; "debug_assert"; "builtin" ]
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
