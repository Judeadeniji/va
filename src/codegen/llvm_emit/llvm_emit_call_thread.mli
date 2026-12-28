val emit_thread_call :
  Llvm_emit_state.state ->
  Va_mir.Mir.value ->
  string ->
  Va_mir.Mir.value list ->
  bool
