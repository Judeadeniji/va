open Va_hir
open Va_mir

val unescape_string : Hir.literal_kind -> string -> string

val const_operand :
  Llvm_emit_state.state -> Mir.value -> Hir.literal_kind -> string -> string
