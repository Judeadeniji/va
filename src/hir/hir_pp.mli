(** Deterministic typed-HIR printer: canonical S-expressions with resolved
    types, stable across runs (AGENTS.md section 3.2). Golden-snapshot format
    for HIR tests; not VA source. Spans are omitted. *)

val ty_to_string : Hir.ty -> string
val mismatch_pair : Hir.ty -> Hir.ty -> string * string
val expr_to_string : Hir.expr -> string
val stmt_to_string : Hir.stmt -> string
val item_to_string : Hir.item -> string
val module_to_string : Hir.module_ -> string
