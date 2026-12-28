open Va_mir

val emit_call :
  Llvm_emit_state.state ->
  Mir.value ->
  Mir.value ->
  Mir.value list ->
  Mir.call_kind ->
  int option ->
  unit
(** Emit a call assigning to the result value, with the post-call panic check
    for VA callees (D-ERR-13). *)
