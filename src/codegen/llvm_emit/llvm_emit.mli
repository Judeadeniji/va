open Va_mir
(** MIR -> LLVM 23.1.x textual [.ll] (D-CMP-3). *)

val emit_module :
  ?source:string * string -> target:Va_base.Target.t -> Mir.module_ -> string
