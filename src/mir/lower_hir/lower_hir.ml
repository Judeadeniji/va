open Va_base
open Va_hir

let lower_fn target item =
  fst (Lower_hir_stmt.lower_fn_item ~target ~fn_names:[] ~global_names:[] item)

let lower_item = lower_fn
let lower_module = Lower_hir_stmt.lower_module
