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

let builtin_variants = function
  | [ "builtin"; "Os" ] ->
      Some [ "linux"; "macos"; "windows"; "freebsd"; "freestanding" ]
  | [ "builtin"; "Arch" ] ->
      Some [ "x86_64"; "aarch64"; "riscv64"; "x86"; "arm"; "wasm32" ]
  | [ "builtin"; "Endian" ] -> Some [ "little"; "big" ]
  | [ "builtin"; "BuildMode" ] ->
      Some [ "debug"; "release_safe"; "release_fast" ]
  | _ -> None
