(** Inferred types for editor display, from the typechecker.

    Types come from the lowered HIR module produced by the same analysis that
    publishes diagnostics, never from guessing at the initializer shape. A
    binding whose type the compiler could not resolve shows no type at all
    rather than a placeholder. In a file with a type error, types that do not
    depend on the error still show, from partial analysis; anything that
    depended on a neutralized region is suppressed rather than guessed. *)

val render_hir_ty : Va_hir.Hir.ty -> string option
(** Source-form rendering of a resolved type: [[3]i32], [collections.List(i32)],
    [?i32], [i32 | ParseError]. [None] for invalid and module types, which have
    no honest display form. *)

val enrich_decls :
  ?recover:bool ->
  cache:Driver_lsp_diag.cache ->
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  Driver_lsp_decls.decl list ->
  Driver_lsp_decls.decl list
(** Fill in declaration details with resolved types: unannotated
    [const]/[var]/parameter declarations gain [: T], annotated ones show the
    resolved type (so [[size]i32] reads [[3]i32]), and functions without a
    written return type gain theirs. Declarations from imported files are
    enriched from those files' own analysis. *)

val inlay_hints :
  cache:Driver_lsp_diag.cache ->
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  target:Va_base.Target.t ->
  string ->
  range:int * int ->
  Driver_lsp_json.json list
(** LSP InlayHint values inside the requested byte range: [: T] type hints (kind
    1) after the name of every unannotated binding, for-loop variable, and
    destructuring parameter name whose inferred type is known, and [name:]
    parameter hints (kind 2) before call arguments whose parameter name is worth
    showing. The first argument collected by a rest parameter is labelled
    [...xs:] and a spread argument [xs:]; later rest elements stay unlabelled.
    Annotated declarations, named arguments, method receivers, and arguments
    that already spell the parameter name never get a hint, except that first
    rest element, whose ellipsis adds information. A bare extern [...] and a
    pattern rest parameter have no name to show. *)

type resolved = {
  rbindings : (string * Va_base.Span.t * string) list;
      (** (name, containing span, rendered type) per resolved binding. *)
  rpatterns : (Va_base.Span.t * string) list;
      (** (pattern span, rendered type) per resolved pattern, so a destructuring
          binding can be annotated as a whole. *)
  rfn_returns : (string * Va_base.Span.t * string) list;
  rclosure_returns : (int * string) list;
      (** (body byte offset, rendered return type) per closure. *)
}

val resolved_types :
  cache:Driver_lsp_diag.cache ->
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  resolved
(** The resolved types behind inlay hints, for code actions that write a type
    into the source or check that removing one changes nothing. *)

val member_ty_at :
  cache:Driver_lsp_diag.cache ->
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  Va_base.Span.t ->
  string option
(** Rendered type of the tuple-index or index expression with exactly this span,
    for member hover. [None] when the typechecker produced no honest type for
    it. *)
