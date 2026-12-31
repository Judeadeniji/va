open Typeck_state
module Ast = Va_syntax.Ast

type defn = {
  dname : string;
  dspan : Va_base.Span.t;
  dpattern : Ast.ty;
  dbinders : string list;
  dsig : Ast.fn_sig;
  dvis : Ast.visibility;
  dunsafe : bool;
  dalias_head : bool;
  dhas_self : bool;
  dgroup : string;
  ddisplay : string;
  dwhere : string option;
}

val strip_owner_params : string list -> Ast.fn_sig -> Ast.fn_sig
val head_args : Ast.ty -> Ast.ty list
val owner_path : Ast.ty -> string list
val imported_defs : ctx -> decls -> Ast.item list -> defn list

val check_pairs :
  error:(string -> Va_base.Span.t -> string -> unit) ->
  defn list ->
  defn list ->
  unit

val bare_names : Ast.ty -> Ast.ident list
