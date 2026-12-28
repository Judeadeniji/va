(** Deterministic canonical MIR printer for [va dump] and golden tests
    (D-CMP-2). Stable across runs: blocks in id order, [%vN] temps, block
    parameters, unwind targets shown. *)

val fn_to_string : Mir.fn -> string
val module_to_string : Mir.module_ -> string
