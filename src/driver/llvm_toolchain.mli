open Va_base

(** LLVM 23.1.x toolchain driver: textual [.ll] -> [opt -passes=verify] -> [llc]
    -> [lld]. Side effects live here, never in pure compiler layers. *)

val build :
  libs:string list ->
  target:Target.t ->
  llvm_ir:string ->
  output:string ->
  (unit, string) result

val emit_asm :
  target:Target.t -> llvm_ir:string -> output:string -> (unit, string) result
