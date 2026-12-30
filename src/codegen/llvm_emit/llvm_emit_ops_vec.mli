(** Vector intrinsic emission: safe slice load/store, shuffle/select, and
    fixed-tree reductions. *)

val intrinsic :
  Llvm_emit_state.state ->
  Va_mir.Mir.value option ->
  string ->
  Va_hir.Hir.ty option ->
  string option ->
  Va_mir.Mir.value list ->
  int option ->
  unit
