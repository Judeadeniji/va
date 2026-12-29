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
}

val exports_of_items :
  reexport_of:(string -> string option) ->
  reexport_literal:(string -> string option) ->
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
