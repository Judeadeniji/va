(** Expression checking: literals with contextual inference, operators, places,
    control expressions, intrinsics, unsafe gating (D-SAF-12). Calls delegate to
    [Typeck_call]. *)

val check :
  Typeck_state.checker ->
  Typeck_state.ctx ->
  Name_res.env ->
  expected:Hir.ty option ->
  Va_syntax.Ast.expr ->
  Hir.expr

val mk : Hir.ty -> Hir.expr_desc -> Va_base.Span.t -> Hir.expr
val invalid : Va_base.Span.t -> Hir.expr
val literal_kind : Va_syntax.Ast.literal_kind -> Hir.literal_kind

val check_assignable :
  Typeck_state.ctx -> Va_base.Span.t -> Hir.ty -> Hir.ty -> string -> unit
