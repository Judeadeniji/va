(** Type functions and monomorphization.

    A function with a [T: type] parameter is a template: it is never emitted as
    written. Each call with concrete type arguments creates one concrete copy
    (monomorphization), so operations in the body are checked per instantiation.
    A function returning [type] creates a concrete type per instantiation;
    returning [struct { ... }] creates a nominal struct whose identity is the
    instantiation, so the same instantiation is the same type and a different
    type argument is a different type.

    A [const] binding whose initializer calls a type-parameter function (or any
    function with only compile-time arguments) and evaluates at compile time is
    materialized as a literal aggregate, string, array, or struct value that
    runtime code can read. Pointers into compile-time memory are rejected. *)

type result = {
  file : Va_syntax.Ast.file;
  diags : Va_base.Diagnostic.t list;
  instantiations : (string * string * Va_base.Span.t) list;
      (** Generated name, display form such as [max(i32)], call span. Used to
          name the instantiation in body diagnostics. *)
}

val expand :
  consts:(string * Typeck_comptime.value) list ->
  layout:(Va_syntax.Ast.ty -> (int * int) option) ->
  offset:(Va_syntax.Ast.ty -> string -> int option) ->
  type_pred:(string -> Va_syntax.Ast.ty -> bool option) ->
  mem_gate:
    ((string * Va_syntax.Ast.field list) list ->
    string ->
    Va_syntax.Ast.ty list ->
    Va_base.Span.t ->
    Va_base.Diagnostic.t list) ->
  ?imported:(string list * Typeck_generic_state.template) list ->
  ?alias_paths:(string list * string) list ->
  ?decl_tys:(string * Va_syntax.Ast.ty list) list ->
  ?imported_fn_rets:(string * string * Va_syntax.Ast.ty) list ->
  ?imported_field_tys:(string * string * string * Va_syntax.Ast.ty) list ->
  ?imported_specs:(string * string * Va_syntax.Ast.fn_sig) list ->
  ?must_consume:Hir.must_consume_decl list ->
  ?current_module:string ->
  Va_syntax.Ast.file ->
  result
