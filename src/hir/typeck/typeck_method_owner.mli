open Typeck_state
module Ast = Va_syntax.Ast

val primitives : string list

type owner_kind =
  | KStruct
  | KEnum
  | KType_fn of int
  | KAlias of Ast.ty
  | KPrimitive
  | KUnion
  | KRecord
  | KFunction
  | KValue
  | KUnknown

type owner_info = {
  oid : string;
  okind : owner_kind;
  opackage : string option;
  ofields : (string * bool) list;
}

val is_type_ty : Ast.ty -> bool
val ret_is_type : Ast.fn_sig -> bool
val local_type_fn_arity : Ast.item list -> string -> int option
val resolve_owner : ctx -> decls -> Ast.item list -> string list -> owner_info

val alias_pattern :
  ctx ->
  decls ->
  Ast.item list ->
  string list ->
  Ast.ty ->
  (string * Ast.ty) option

val alias_kind : Ast.ty -> owner_kind option
val same_package : ctx -> string -> bool
val members_of_canonical : ctx -> string -> Hir.member list option
val is_type_binding : Ast.item list -> string -> bool
