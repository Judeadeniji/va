open Typeck_generic_state
module Ast = Va_syntax.Ast

val transform_block :
  ops -> state -> int -> subst -> locals -> Ast.block -> Ast.block

val transform_block_expected :
  ops ->
  state ->
  int ->
  subst ->
  locals ->
  Ast.ty option ->
  Ast.block ->
  Ast.block

val transform_binding :
  ops ->
  state ->
  int ->
  subst ->
  locals ->
  Ast.binding ->
  Va_base.Span.t ->
  Ast.binding * Ast.stmt list

val type_binding_item :
  ops ->
  state ->
  int ->
  subst ->
  Ast.binding ->
  Va_base.Span.t ->
  Ast.item option

val transform_item : ops -> state -> int -> subst -> Ast.item -> Ast.item
