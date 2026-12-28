module Ast = Va_syntax.Ast

type value =
  | VInt of int64
  | VFloat of float
  | VBool of bool
  | VStr of string
  | VArray of value list
  | VRecord of string option * (string * value) list

type fn_decl = string * Ast.fn_sig * Ast.block

val eval :
  consts:(string * value) list -> fns:fn_decl list -> Ast.expr -> value option
(** D-MET-1 compile-time evaluation with step limit; [None] on failure. *)

val eval_int :
  consts:(string * value) list -> fns:fn_decl list -> Ast.expr -> int64 option
