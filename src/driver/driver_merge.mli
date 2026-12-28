val rename_mir_module : string -> Va_mir.Mir.module_ -> Va_mir.Mir.module_
val merge_mir : Va_mir.Mir.module_ list -> Va_mir.Mir.module_
val dedup_by : ('a -> string) -> 'a list -> 'a list
