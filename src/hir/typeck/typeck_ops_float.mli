(** Checking for the float hardware intrinsics (decision 0098): [@sqrt],
    [@fabs], [@ceil], [@floor], [@trunc], [@rint], [@fma]. Scalar [f32]/[f64],
    one shared type, and availability from the declared target's feature facts:
    no guaranteed instruction is a compile error, never a libm call. *)

val is_float_intrinsic : string -> bool

val check :
  Typeck_state.ctx -> Va_base.Span.t -> string -> Hir.expr list -> Hir.ty
