val adapt_literal : Typeck_state.ctx -> Hir.expr -> Hir.ty -> Hir.expr
val int_bits : Hir.int_width -> int
val prim_bits : Hir.ty -> int option
