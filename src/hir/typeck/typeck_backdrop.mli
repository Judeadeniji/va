(** Type-based sink rules for the frame-bound [backdrop.Backdrop] view:
    recursive containment on expanded types, and the container call-site
    diagnostic. The MIR escape pass enforces the general sinks; this module
    covers call sites whose storing instruction lives inside a generic
    instantiation. *)

val contains : Typeck_state.ctx -> Hir.ty -> bool
(** [contains ctx ty] is true when [ty] contains a [backdrop.Backdrop] view at
    any depth, expanding nested structs, enum payloads, generic instantiations,
    aliases, and type-function results. A function type does not contain a view.
*)

val fix : string
(** The plain-language fix naming [backdrop.OwnedBackdrop]. *)

val report : Typeck_state.ctx -> Va_base.Span.t -> string -> unit
(** Report E0511 for a view reaching the named sink. *)

val check_container_call :
  Typeck_state.ctx -> Va_base.Span.t -> string -> Hir.fn_ty -> unit
(** Reject a container or heap-allocation call (by defining-function base name)
    whose parameters or result contain a view. *)

val check_container_name :
  Typeck_state.ctx -> Va_base.Span.t -> string -> Hir.fn_ty -> unit
(** Like [check_container_call], taking a generic instantiation name
    ([list_push$<hash>$...]) and checking only collections/mem bases. *)

val check_container_callee :
  Typeck_state.ctx -> Va_base.Span.t -> Va_syntax.Ast.expr -> Hir.fn_ty -> unit
(** Like [check_container_name], taking the callee expression. *)
