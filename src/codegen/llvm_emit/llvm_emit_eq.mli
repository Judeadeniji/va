open Va_mir

val aggregate_eq :
  Llvm_emit_state.state ->
  Mir.value ->
  Mir.value ->
  string ->
  string ->
  bool ->
  string
