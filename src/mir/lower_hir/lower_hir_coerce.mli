open Va_hir

val zero : Lower_hir_builder.state -> Hir.ty -> Va_base.Span.t -> Mir.value

val const_int :
  Lower_hir_builder.state -> int -> Hir.ty -> Va_base.Span.t -> Mir.value

val is_error_ty : Lower_hir_builder.state -> Hir.ty -> bool
val coerces_to : Lower_hir_builder.state -> Hir.ty -> Hir.ty -> bool

val coerce :
  Lower_hir_builder.state -> Mir.value -> Hir.ty -> Va_base.Span.t -> Mir.value

val checked_binop :
  Lower_hir_builder.state -> Va_syntax.Ast.binop -> Hir.ty -> bool

val elem_ty_of : Hir.ty -> Hir.ty

val union_member_test :
  Lower_hir_builder.state -> Mir.value -> Hir.ty -> Va_base.Span.t -> Mir.value
