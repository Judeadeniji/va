val rename_mir_module : string -> Va_mir.Mir.module_ -> Va_mir.Mir.module_
(** Rename a dependency module by canonical defining path: symbols and nominal
    type identity both follow the path. *)

val qualify_decl_item :
  string -> string list -> Va_hir.Hir.item -> Va_hir.Hir.item
(** Qualify a dependency type declaration by canonical defining path. *)

val merge_mir : Va_mir.Mir.module_ list -> Va_mir.Mir.module_
val dedup_by : ('a -> string) -> 'a list -> 'a list
