open Va_mir
(** Facade for the [va.codegen] library: LLVM textual emission and the in-memory
    UB-containment check. Pure; no I/O. *)

module Llvm_emit = Llvm_emit
module Verify_ub_free = Verify_ub_free

val emit_module :
  ?source:string * string ->
  ?debug_info:bool ->
  ?sanitize:string list ->
  target:Va_base.Target.t ->
  Mir.module_ ->
  string

val check_llvm_ir : string -> (unit, string) result
val check_optimized_llvm_ir : string -> (unit, string) result
