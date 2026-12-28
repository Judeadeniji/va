val collect_strings :
  ?source:string * string -> Va_mir.Mir.module_ -> (string * string) list

val esc : string -> string

val collect_declarations :
  Llvm_emit_type.ctx -> Va_mir.Mir.module_ -> string list -> string list
