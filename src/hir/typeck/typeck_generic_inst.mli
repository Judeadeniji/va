open Typeck_generic_state
module Ast = Va_syntax.Ast

val type_args_of_call :
  ops ->
  state ->
  int ->
  subst ->
  template ->
  Ast.arg list ->
  Va_base.Span.t ->
  Ast.ty list option

val value_args_of_call : template -> Ast.arg list -> Ast.arg list

val instantiate_fn :
  ops -> state -> int -> template -> Ast.ty list -> Va_base.Span.t -> string

val instantiate_type :
  ops -> state -> int -> template -> Ast.ty list -> Va_base.Span.t -> Ast.ty

val layout_of : ops -> state -> Ast.ty -> (int * int) option
val ty_of_type_arg : ops -> state -> int -> subst -> Ast.expr -> Ast.ty option
