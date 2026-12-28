open Va_mir

val slot_name : Mir.slot -> string
val result_name : Mir.value -> string
val emit_instr : Llvm_emit_state.state -> Mir.instr -> unit
