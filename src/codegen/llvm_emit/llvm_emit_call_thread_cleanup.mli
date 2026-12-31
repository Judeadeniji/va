(** Per-spawn-site failure cleanup: when starting a child fails, the child body
    never runs, so every must-consume argument and capture moved into the spawn
    is finished exactly once by generated code in the parent instead of leaking.
*)

val emit :
  Llvm_emit_state.state ->
  arg_offsets:(Va_mir.Mir.ty * int) list ->
  capture_tys:Va_mir.Mir.ty list ->
  string option
(** [emit st ~arg_offsets ~capture_tys] generates an internal cleanup function
    into the pending definitions and returns its symbol, or [None] when no
    argument or capture is must-consume. The cleanup function takes the spawn
    state block pointer: arguments live at their state offsets, captures in the
    copied environment whose pointer is stored in the state block. *)
