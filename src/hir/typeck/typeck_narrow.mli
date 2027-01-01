(** Flow narrowing recognizer: places a condition proves on each side. *)

val facts_of :
  Typeck_state.ctx ->
  Name_res.env ->
  Va_syntax.Ast.expr ->
  Typeck_state.narrowing_fact list

val apply :
  Typeck_state.ctx ->
  Typeck_state.narrowing_fact list ->
  then_side:bool ->
  Typeck_state.ctx

val excluded_for : Typeck_state.ctx -> string -> Va_base.Span.t -> string list
(** Enum/bool variants flow has ruled out for a place key and binding span. *)

val case_names : Typeck_state.ctx -> Hir.ty -> string list option
(** Fixed case set of an enum or bool type, for exhaustiveness. *)

val declared_place_of :
  Typeck_state.ctx ->
  Name_res.env ->
  Va_syntax.Ast.expr ->
  (string * Hir.ty * Va_base.Span.t) option
(** Like [place_of], but with the declared type, not the narrowed one. *)

val place_of :
  Typeck_state.ctx ->
  Name_res.env ->
  Va_syntax.Ast.expr ->
  (string * Hir.ty * Va_base.Span.t) option
(** The place a check talks about (a name, or one field of a name), with its
    current (possibly narrowed) type and binding span. *)

val is_error_known :
  Typeck_state.ctx -> Name_res.env -> Va_syntax.Ast.expr -> bool option
(** Known answer for a redundant [@is_error] on a place already narrowed past
    (or onto) the error side of its declared error union. *)

val is_null_known :
  Typeck_state.ctx -> Name_res.env -> Va_syntax.Ast.expr -> bool option
(** Known answer for a redundant null check on a place already narrowed past (or
    onto) null in its declared type. *)

