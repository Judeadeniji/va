val int_literal_value : string -> int64 option
val int_literal_magnitude : string -> (bool * string) option
val int_literal_fits : string -> Hir.int_width -> bool
val literal_base_ty : string -> Hir.ty option
val int_literal_default_width : string -> Hir.int_width option
