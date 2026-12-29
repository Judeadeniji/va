(** Shared definitions for #[synchronized] interface validation: the claim,
    exposure rules, and receiver-derived taint. *)

type fn_info = {
  fname : string;
  fvis : Hir.visibility;
  fparams : (string option * Hir.ty) list;
  fret : Hir.ty;
  fextern : string option;
  fbody : Hir.block option;
  fspan : Va_base.Span.t;
}

exception Unclassifiable of string

val fail : string -> 'a
val canonical : Typeck_state.ctx -> string list -> string list
val is_sync_handle_path : string list -> bool
val is_synchronized_path : Typeck_state.ctx -> string list -> bool
val is_synchronized_ty : Typeck_state.ctx -> Hir.ty -> bool
val is_backdrop_view_path : Typeck_state.ctx -> string list -> bool
val exposes : Typeck_state.ctx -> string list list -> Hir.ty -> bool

type env = {
  ctx : Typeck_state.ctx;
  fns : fn_info list;
  var_globals : string list;
  tainted : string list;
  params : string list;
  visited : string list;
}

val tainted : env -> Hir.expr -> bool
val pattern_names : Hir.pattern -> string list
val param_names : fn_info -> string list
