(** Compile-time [fmt] format-string validation (D-STD-4, D-STD-10).

    Literal templates are checked in HIR: placeholder arity, positional index
    bounds, named placeholder resolution against locals in scope, and
    specifier-to-type compatibility. Non-literal templates are runtime-parsed
    (D-STD-4) and not checked here. *)

val validate :
  Typeck_state.ctx ->
  Va_base.Span.t ->
  template:string ->
  positional:Hir.ty list ->
  named:(string -> Hir.ty option) ->
  unit
(** [template] is the decoded string contents. Diagnostics are E0310. *)

val decode_string_literal : string -> string option
(** Decode a VA string lexeme (quotes/escapes) to its contents. *)
