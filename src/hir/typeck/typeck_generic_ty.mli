open Typeck_generic_state
module Ast = Va_syntax.Ast

val transform_ty : ops -> state -> int -> subst -> Ast.ty -> Ast.ty
val transform_field : ops -> state -> int -> subst -> Ast.field -> Ast.field
val transform_sig : ops -> state -> int -> subst -> Ast.fn_sig -> Ast.fn_sig

val transform_pattern :
  ops -> state -> int -> subst -> Ast.pattern -> Ast.pattern
