(** Canonical standard library identity for container formations: package
    resolution through entry modules, implementation file paths, aliases,
    re-exports, and instantiation mangling, plus annotated must-consume type
    recognition. *)

val template_pkg : Typeck_generic_state.template -> string option
val template_is : string -> string -> Typeck_generic_state.template -> bool
val template_in_package : string -> Typeck_generic_state.template -> bool
val path_pkg : Typeck_generic_state.state -> string list -> string option
val last_name : string list -> string
val base_name : string -> string

val decl_members :
  Typeck_generic_state.state -> string list -> Va_syntax.Ast.ty list option

val is_annotated : Typeck_generic_state.state -> string list -> bool
val is_user_annotated : Typeck_generic_state.state -> string list -> bool

val annotated_instantiation :
  Typeck_generic_state.state ->
  string ->
  (Typeck_generic_state.template * Va_syntax.Ast.ty list) option

val container_kind :
  Typeck_generic_state.state -> string list -> [ `Owning | `Fixed ] option

val is_annotated_path : Typeck_generic_state.state -> string list -> bool
val resolve_prefix : Typeck_generic_state.state -> string list -> string
val pkg_of_identity : string -> string option
