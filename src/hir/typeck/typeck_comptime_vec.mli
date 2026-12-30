module Ast = Va_syntax.Ast

val scalar_binary :
  Ast.binop ->
  Typeck_comptime_env.ivalue ->
  Typeck_comptime_env.ivalue ->
  Typeck_comptime_env.ivalue

val vec_binary :
  Ast.binop ->
  string option * Typeck_comptime_env.ivalue list ->
  string option * Typeck_comptime_env.ivalue list ->
  Typeck_comptime_env.ivalue

val vec_unary :
  Ast.unop ->
  string option ->
  Typeck_comptime_env.ivalue list ->
  Typeck_comptime_env.ivalue

val shuffle_vec :
  string option * Typeck_comptime_env.ivalue list ->
  Typeck_comptime_env.ivalue list ->
  Typeck_comptime_env.ivalue list ->
  Typeck_comptime_env.ivalue

val select_vec :
  Typeck_comptime_env.ivalue list ->
  string option * Typeck_comptime_env.ivalue list ->
  Typeck_comptime_env.ivalue list ->
  Typeck_comptime_env.ivalue

val reduce_vec :
  string ->
  string option ->
  Typeck_comptime_env.ivalue list ->
  Typeck_comptime_env.ivalue
