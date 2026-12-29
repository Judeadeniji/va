open Typeck_generic_state
module Ast = Va_syntax.Ast

val transform_expr :
  ops -> state -> int -> subst -> locals -> Ast.expr -> Ast.expr

val receiver_ty : ops -> state -> locals -> Ast.expr -> Ast.ty option
