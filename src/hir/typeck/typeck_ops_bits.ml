open Typeck_state
module T = Typeck_types
open Typeck_expr_common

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

let int_bits = function
  | Hir.I8 | Hir.U8 -> 8
  | Hir.I16 | Hir.U16 -> 16
  | Hir.I32 | Hir.U32 -> 32
  | Hir.I64 | Hir.U64 -> 64
  | Hir.Isize | Hir.Usize -> 64

let prim_bits = function
  | Hir.Ty_int w -> Some (int_bits w)
  | Hir.Ty_float bits -> Some bits
  | Hir.Ty_bool -> Some 8
  | Hir.Ty_char -> Some 32
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ ->
      Some 64
  | _ -> None
