module Ast = Va_syntax.Ast

type value =
  | VInt of int64
  | VFloat of float
  | VBool of bool
  | VStr of string
  | VArray of value list
  | VVec of string option * value list
  | VRecord of string option * (string * value) list

type ivalue =
  | IInt of int64 * string option
  | IFloat of float
  | IBool of bool
  | IStr of string
  | IArray of ivalue list
  | IVec of string option * ivalue list
  | IRecord of string option * (string * ivalue) list

exception Fail
exception Return of ivalue
exception Break of ivalue option
exception Continue

type env

val make_env : unit -> env
val env_lookup : env -> string -> ivalue option
val env_bind : env -> string -> ivalue -> unit
val env_assign : env -> string -> ivalue -> unit
val env_depth : env -> int
val env_set_depth : env -> int -> unit
val env_restore : env -> int -> unit
val of_value : value -> ivalue
val to_value : ivalue -> value
val int_literal : string -> int64 option
val decode_escapes : string -> string
val char_literal_value : string -> int64 option
val width_of_ast_ty : Ast.ty option -> string option
val tag_width : string option -> ivalue -> ivalue
val tag_lane : string option -> ivalue -> ivalue
val round_f32 : float -> float
val is_lane_name : string -> bool

val int_binary :
  Ast.binop -> int64 * string option -> int64 * string option -> ivalue

val bind_pattern : env -> Ast.pattern -> ivalue -> unit
val bind_call_args : env -> Ast.fn_sig -> (Ast.arg * ivalue) list -> unit
val free_names : Ast.expr -> string list
