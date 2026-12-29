type imported = {
  user_modules : (string * (string * Hir.ty * Hir.visibility) list) list;
  imported_structs : (string * Hir.field list) list;
  imported_enums : (string * bool * Hir.variant list * Hir.visibility) list;
  imported_aliases : (string * Hir.ty * Hir.visibility) list;
  struct_layouts : (string * Hir.layout) list;
  comptime_consts : (string * Typeck_comptime.value) list;
  comptime_widths : (string * string) list;
}

val metadata_item :
  Va_syntax.Ast.file ->
  (string * Typeck_comptime.value) list ->
  (string * string) list ->
  Hir.item option
(** Synthetic private alias item encoding exported type/comptime metadata, or
    [None] when the module exports nothing. See the implementation for why this
    channel exists. *)

val process_imports :
  user_modules:(string * (string * Hir.ty * Hir.visibility) list) list ->
  imported_structs:(string * Hir.field list) list ->
  imported_enums:(string * bool * Hir.variant list * Hir.visibility) list ->
  imported_aliases:(string * Hir.ty * Hir.visibility) list ->
  import_aliases:(string * string) list ->
  imported
(** Qualify imported nominal types by defining module and seed cross-module
    comptime const values under ["alias.NAME"] keys. *)
