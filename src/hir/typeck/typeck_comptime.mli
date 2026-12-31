module Ast = Va_syntax.Ast

type value =
  | VInt of int64
  | VFloat of float
  | VBool of bool
  | VStr of string
  | VArray of value list
  | VVec of string option * value list
  | VRecord of string option * (string * value) list

type fn_decl = string * Ast.fn_sig * Ast.block

val ast_ty_equal : Ast.ty -> Ast.ty -> bool
(** Structural equality of written types. Semantic identity (aliases,
    re-exports, nominal declarations) is the caller's resolver; this is exact
    once generic expansion has substituted concrete types. *)

val eval_result :
  consts:(string * value) list ->
  ?const_widths:(string * string) list ->
  fns:fn_decl list ->
  ?layout:(Ast.ty -> (int * int) option) ->
  ?offset:(Ast.ty -> string -> int option) ->
  ?type_pred:(string -> Ast.ty -> bool option) ->
  ?type_eq:(Ast.ty -> Ast.ty -> bool option) ->
  ?vec_shape:(Ast.ty -> (string option * int) option) ->
  Ast.expr ->
  (value, string option) result
(** D-MET-1 compile-time evaluation with step limit. [Error (Some msg)] is a
    specific failure (overflow, division by zero, shift out of range) with a
    plain-language message; [Error None] means the expression is not
    compile-time evaluable. [layout]/[offset] supply type layout for
    [@size_of]/[@align_of]/[@offset_of]; without them only primitive types have
    a known size. Cross-module comptime consts are looked up in [consts] under
    ["alias.NAME"] keys. *)

val eval :
  consts:(string * value) list ->
  ?const_widths:(string * string) list ->
  fns:fn_decl list ->
  ?layout:(Ast.ty -> (int * int) option) ->
  ?offset:(Ast.ty -> string -> int option) ->
  ?type_pred:(string -> Ast.ty -> bool option) ->
  ?type_eq:(Ast.ty -> Ast.ty -> bool option) ->
  ?vec_shape:(Ast.ty -> (string option * int) option) ->
  Ast.expr ->
  value option

val eval_int :
  consts:(string * value) list ->
  ?const_widths:(string * string) list ->
  fns:fn_decl list ->
  ?layout:(Ast.ty -> (int * int) option) ->
  ?offset:(Ast.ty -> string -> int option) ->
  ?type_pred:(string -> Ast.ty -> bool option) ->
  ?type_eq:(Ast.ty -> Ast.ty -> bool option) ->
  ?vec_shape:(Ast.ty -> (string option * int) option) ->
  Ast.expr ->
  int64 option
