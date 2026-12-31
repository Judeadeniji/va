open Typeck_generic_state
module Ast = Va_syntax.Ast

val transform_expr :
  ops -> state -> int -> subst -> locals -> Ast.expr -> Ast.expr

val transform_expr_expected :
  ops ->
  state ->
  int ->
  subst ->
  locals ->
  Ast.ty option ->
  Ast.expr ->
  Ast.expr

val receiver_ty : ops -> state -> subst -> locals -> Ast.expr -> Ast.ty option
