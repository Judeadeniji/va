open Va_hir
open Va_mir

(** Constants, conversions, aggregate construction/extraction for LLVM emission.
    Emits into the shared state buffer. *)

val const_operand :
  Llvm_emit_state.state -> Mir.value -> Hir.literal_kind -> string -> string

val convert : Llvm_emit_state.state -> Mir.value -> string -> Mir.ty -> string
(** [convert st v operand target]: operand text of [v] converted to [target]
    type, emitting instructions as needed. *)

val convert_checked_int :
  Llvm_emit_state.state -> Mir.value -> string -> Mir.ty -> int option -> string
(** [@int_cast]: traps on overflow/underflow (D-SAF-8). *)

val build_aggregate :
  Llvm_emit_state.state ->
  Mir.ty ->
  Mir.aggregate_kind ->
  Mir.value list ->
  string list ->
  string
(** [build_aggregate st ty kind values operands] *)

val extract :
  Llvm_emit_state.state -> Mir.value -> string -> string -> Mir.ty -> string
(** [extract st base operand field result_ty] *)

val aggregate_eq :
  Llvm_emit_state.state ->
  Mir.value ->
  Mir.value ->
  string ->
  string ->
  bool ->
  string
(** Equality/inequality for aggregate values via leaf comparison. *)

val unescape_string : Hir.literal_kind -> string -> string
