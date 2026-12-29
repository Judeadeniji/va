(** Binding types read out of HIR, for editor type display. *)

type binding_ty = {
  bname : string;
  bspan : Va_base.Span.t;
      (** Span containing the binding's name span. Matching picks the smallest
          containing span, so shadowing and nested closures resolve to the inner
          binding. *)
  bty : string;  (** Rendered type, in source form. *)
  bdep : Va_base.Span.t option;
      (** The expression the type was inferred from (initializer, iterable,
          condition, scrutinee), when there is one. *)
}

val binding_tys_of_hir :
  Va_hir.Hir.module_ ->
  binding_ty list
  * (Va_base.Span.t * string * Va_base.Span.t option) list
  * (int * int * string) list
  * (Va_base.Span.t * string) list
  * (Va_base.Span.t * string) list
(** Bindings, pattern types with their dependency spans, call argument
    parameter-name hints, closure return types keyed by body span, and member
    expression types (tuple index and index) keyed by span. *)

val fn_returns_of_hir :
  Va_hir.Hir.module_ ->
  (string * Va_base.Span.t * string * Va_base.Span.t option) list
(** Function name, item span, rendered return type, and body span. *)
