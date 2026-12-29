module Ast = Va_syntax.Ast

type template = {
  tname : string;
  titem : Ast.item;
  tsig : Ast.fn_sig;
  tbody : Ast.block;
  ttype_params : (string * int) list;
  tret_type : bool;
}

type state = {
  templates : template list;
  consts : (string * Typeck_comptime.value) list;
  layout : Ast.ty -> (int * int) option;
  offset : Ast.ty -> string -> int option;
  mutable diags : Va_base.Diagnostic.t list;
  mutable generated : Ast.item list;
  mutable cache : (string * string) list;
  mutable structs : (string * Ast.field list) list;
  mutable struct_insts : (string * (string * Ast.ty list)) list;
  mutable aliases : (string * Ast.ty) list;
  mutable fn_decls : Typeck_comptime.fn_decl list;
  mutable instantiations : (string * string * Va_base.Span.t) list;
  mutable count : int;
  mutable capped : bool;
}

type subst = (string * Ast.ty) list
type locals = (string * Ast.ty) list

type ops = {
  ty : state -> int -> subst -> Ast.ty -> Ast.ty;
  field : state -> int -> subst -> Ast.field -> Ast.field;
  sig_ : state -> int -> subst -> Ast.fn_sig -> Ast.fn_sig;
  pattern : state -> int -> subst -> Ast.pattern -> Ast.pattern;
  expr : state -> int -> subst -> locals -> Ast.expr -> Ast.expr;
  block : state -> int -> subst -> locals -> Ast.block -> Ast.block;
  item : state -> int -> subst -> Ast.item -> Ast.item;
  binding :
    state ->
    int ->
    subst ->
    locals ->
    Ast.binding ->
    Va_base.Span.t ->
    Ast.binding * Ast.stmt list;
  type_binding :
    state -> int -> subst -> Ast.binding -> Va_base.Span.t -> Ast.item option;
  instantiate_fn :
    state -> int -> template -> Ast.ty list -> Va_base.Span.t -> string;
  instantiate_type :
    state -> int -> template -> Ast.ty list -> Va_base.Span.t -> Ast.ty;
  type_args :
    state ->
    int ->
    subst ->
    template ->
    Ast.arg list ->
    Va_base.Span.t ->
    Ast.ty list option;
  value_args : template -> Ast.arg list -> Ast.arg list;
  receiver_ty : state -> locals -> Ast.expr -> Ast.ty option;
  layout : state -> Ast.ty -> (int * int) option;
  type_arg : state -> int -> subst -> Ast.expr -> Ast.ty option;
}

val max_depth : int
val max_value_nodes : int
val error : state -> Va_base.Span.t -> string -> unit
val is_type_ty : Ast.ty -> bool
val type_params_of : Ast.fn_sig -> (string * int) list
val ret_is_type : Ast.fn_sig -> bool
val ident : string -> Va_base.Span.t -> Ast.ident
val ty_name : string -> Va_base.Span.t -> Ast.ty
val pretty_ty : Ast.ty -> string
val mangled : string -> Ast.ty list -> string
val display : string -> Ast.ty list -> string
val value_nodes : Typeck_comptime.value -> int
val ty_has_pointer : Ast.ty -> bool
val expr_of_value : Va_base.Span.t -> Typeck_comptime.value -> Ast.expr
val template_of : state -> string -> template option
val check_cap : state -> Va_base.Span.t -> string -> bool
val is_materializable_ret : state -> Ast.ty -> bool
val encode_ty : Ast.ty -> string
