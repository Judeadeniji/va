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
    error ctx "E0300" span
      (what ^ ": expected " ^ expected_s ^ ", found " ^ found_s
     ^ ". VA does not convert types automatically; convert explicitly, for \
        example `" ^ Hir_pp.ty_to_string dst
     ^ "(value)`, if that is what you meant")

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
