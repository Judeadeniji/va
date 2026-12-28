open Va_mir

val assign : Llvm_emit_state.state -> Mir.value option -> string -> unit
val assign_typed : Llvm_emit_state.state -> Mir.value option -> string -> unit

val binary :
  Llvm_emit_state.state ->
  Mir.value option ->
  Va_syntax.Ast.binop ->
  Mir.value ->
  Mir.value ->
  bool ->
  int option ->
  unit

val intrinsic :
  Llvm_emit_state.state ->
  Mir.value option ->
  string ->
  Mir.ty option ->
  string option ->
  Mir.value list ->
  int option ->
  unit
