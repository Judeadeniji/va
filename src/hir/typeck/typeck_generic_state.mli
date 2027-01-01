module Ast = Va_syntax.Ast

type template = {
  tname : string;
  tkey : string;
  tdisplay : string;
  tmodule : string option;
  tenv_members : string list;
  tenv_imports : (string * string) list;
  tvis : Ast.visibility;
  titem : Ast.item;
  tsig : Ast.fn_sig;
  tbody : Ast.block;
  ttype_params : (string * int) list;
  towner : Ast.ty option;
  tbinders : string list;
  tret_type : bool;
}

type state = {
  templates : template list;
  imported_paths : (string list * template) list;
  alias_paths : (string list * string) list;
  current_module : string option;
  mutable env : template option;
  consts : (string * Typeck_comptime.value) list;
  layout : Ast.ty -> (int * int) option;
  offset : Ast.ty -> string -> int option;
  type_pred : string -> Ast.ty -> bool option;
  mem_gate :
    (string * Ast.field list) list ->
    string ->
    Ast.ty list ->
    Va_base.Span.t ->
    Va_base.Diagnostic.t list;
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
  decl_tys : (string * Ast.ty list) list;
      (** Member types of named struct, enum, and alias declarations, keyed by
          canonical identity or bare name. *)
  imported_fn_rets : (string * string * Ast.ty) list;
  imported_specs : (string * string * Ast.fn_sig) list;
      (** Declared return types of imported plain functions and associated
          constructors: canonical module, member name, return type. *)
  (* canonical module, specialization symbol, signature *)
  imported_field_tys : (string * string * string * Ast.ty) list;
      (** Declared field types of imported structs: canonical module, struct
          name, field name, field type. *)
  mutable span_stack : Va_base.Span.t list;
      (** Call spans of the generic instantiations being expanded, innermost
          first. *)
  mutable reported_formations : (string * Va_base.Span.t * string) list;
  mutable ret_ty : Ast.ty option;
      (** Container formations already reported by the must-consume container
          gate: formation key, span, and type-argument key. *)
  must_consume_decls : Hir.must_consume_decl list;
}

type subst = (string * Ast.ty) list
type locals = (string * Ast.ty) list

val subst_written_ty : subst -> Ast.ty -> Ast.ty

type ops = {
  ty : state -> int -> subst -> Ast.ty -> Ast.ty;
  field : state -> int -> subst -> Ast.field -> Ast.field;
  sig_ : state -> int -> subst -> Ast.fn_sig -> Ast.fn_sig;
  pattern : state -> int -> subst -> Ast.pattern -> Ast.pattern;
  expr : state -> int -> subst -> locals -> Ast.expr -> Ast.expr;
  expr_expected :
    state -> int -> subst -> locals -> Ast.ty option -> Ast.expr -> Ast.expr;
  block : state -> int -> subst -> locals -> Ast.block -> Ast.block;
  block_expected :
    state -> int -> subst -> locals -> Ast.ty option -> Ast.block -> Ast.block;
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
  receiver_ty : state -> subst -> locals -> Ast.expr -> Ast.ty option;
  layout : state -> Ast.ty -> (int * int) option;
  type_arg : state -> int -> subst -> Ast.expr -> Ast.ty option;
}

val ast_type_eq : state -> Ast.ty -> Ast.ty -> bool option
(** Type identity during generic expansion: type bindings expand, then written
    types compare structurally. *)

val max_depth : int
val max_value_nodes : int
val error : state -> Va_base.Span.t -> string -> unit
val error_code : state -> string -> Va_base.Span.t -> string -> unit
val is_type_ty : Ast.ty -> bool
val type_params_of : Ast.fn_sig -> (string * int) list
val ret_is_type : Ast.fn_sig -> bool
val ident : string -> Va_base.Span.t -> Ast.ident
val ty_name : string -> Va_base.Span.t -> Ast.ty
val pretty_ty : state -> Ast.ty -> string
val mangled : string -> Ast.ty list -> string
val display : state -> string -> Ast.ty list -> string
val value_nodes : Typeck_comptime.value -> int
val ty_has_pointer : Ast.ty -> bool

val expr_of_value :
  state -> Va_base.Span.t -> Ast.ty option -> Typeck_comptime.value -> Ast.expr

val template_of : state -> string -> template option
val template_of_key : state -> string -> template option
val template_of_path : state -> string list -> template option
val mangled_template : template -> Ast.ty list -> string
val display_template : state -> template -> Ast.ty list -> string
val qualify_path : state -> string list -> string list
val check_cap : state -> Va_base.Span.t -> string -> bool
val is_materializable_ret : state -> Ast.ty -> bool
val encode_ty : Ast.ty -> string

val transform_name_of :
  ops ->
  state ->
  int ->
  subst ->
  locals ->
  Va_syntax.Ast.expr ->
  Va_syntax.Ast.expr list ->
  Va_syntax.Ast.expr option
