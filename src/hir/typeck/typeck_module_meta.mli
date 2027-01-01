type imported = {
  user_modules : (string * Hir.member list) list;
  module_ids : (string * string) list;
  same_package_modules : string list;
  imported_structs : (string * Hir.field list) list;
  imported_enums : (string * bool * Hir.variant list * Hir.visibility) list;
  imported_aliases : (string * Hir.ty * Hir.visibility) list;
  struct_layouts : (string * Hir.layout) list;
  comptime_consts : (string * Typeck_comptime.value) list;
  comptime_widths : (string * string) list;
  synchronized_types : string list list;
  must_consume_decls : Hir.must_consume_decl list;
}

type reexport_target = {
  rt_module : string;
  rt_name : string;
  rt_member : Hir.member;
}

val resolve_reexport_path :
  user_modules:(string * string * bool * Hir.member list) list ->
  import_aliases:(string * string) list ->
  string list ->
  reexport_target option
(** Resolve a written [alias.member...] path to the original declaration it
    re-exports, following module and single-item re-export chains. [None] for
    variables, module re-exports, and non-import paths. *)

val resolve_reexport_path_qualified :
  user_modules:(string * Hir.member list) list ->
  import_aliases:(string * string) list ->
  module_ids:(string * string) list ->
  string list ->
  reexport_target option

val resolve_namespace_path_qualified :
  user_modules:(string * Hir.member list) list ->
  import_aliases:(string * string) list ->
  module_ids:(string * string) list ->
  string list ->
  string option
(** The canonical module a written path names as a namespace, following module
    re-export chains ([mem.heap]). *)

val path_of_hir_init : Hir.expr -> string list option

val exports_of_items :
  reexport_of:(string -> string option) ->
  reexport_literal:(string -> string option) ->
  ?user_modules:(string * string * bool * Hir.member list) list ->
  ?import_aliases:(string * string) list ->
  ?templates:Va_syntax.Ast.item list ->
  ?must_consume:Hir.must_consume_decl list ->
  ?template_env:Hir.template_env ->
  Hir.item list ->
  (string * Typeck_comptime.value) list ->
  (string * string) list ->
  Hir.member list
(** Exported members of a checked module, with binding kind, initializer, and
    evaluated const value carried in each member. *)

val process_imports :
  user_modules:(string * string * bool * Hir.member list) list ->
  import_aliases:(string * string) list ->
  imported
(** Qualify imported nominal types by canonical defining path and seed
    cross-module comptime const values under ["alias.NAME"] keys, following
    re-export chains. *)

val imported_templates :
  user_modules:(string * string * bool * Hir.member list) list ->
  import_aliases:(string * string) list ->
  (string list * Typeck_generic_state.template) list
  * (string list * string) list
(** Access paths to imported type-function templates (direct, re-exported, and
    internal private helpers) plus written module paths mapped to canonical
    module identities. *)
