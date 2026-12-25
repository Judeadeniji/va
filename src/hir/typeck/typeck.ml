open Va_base

let check_expr _target (e : Hir.expr) = Ok e
let check_item _target (i : Hir.item) = Ok i
let check_format_string _target (_fmt : string) = Ok ()
