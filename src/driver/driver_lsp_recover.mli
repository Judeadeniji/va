(** Partial analysis recovery for editor type display.

    When a file does not typecheck, the whole-module HIR is discarded and every
    inferred type in the file disappears with it. Recovery neutralizes the
    smallest replaceable region around each error (a statement, a switch arm, a
    guard, an annotated initializer, a function body, or as a last resort a
    whole declaration) with same-length placeholder text, then re-analyzes. Byte
    offsets elsewhere in the file do not move, so types read from the recovered
    HIR line up with the original text. Dependents of a removed declaration fail
    in the next round and are neutralized in turn, which prunes anything whose
    type depended on the error instead of inventing a type for it.

    Recovery is only for type display. Diagnostics always come from the original
    analysis, unchanged. *)

val neutralize :
  Va_base.Target.t ->
  text:string ->
  already:Va_base.Span.t list ->
  Va_base.Diagnostic.t list ->
  (Va_base.Span.t * string) list
(** One same-length replacement per error, choosing the smallest region that
    contains the error and has not already been neutralized. An error inside an
    already neutralized region escalates to the next larger region around it.
    Empty when no error has a usable region. *)

val apply : string -> (Va_base.Span.t * string) list -> string
(** Apply same-length replacements, preserving every other byte offset in the
    text. *)

val recover :
  Va_base.Target.t ->
  text:string ->
  analyze:(string -> Va_base.Diagnostic.t list * Va_hir.Hir.module_ option) ->
  Va_base.Diagnostic.t list ->
  Va_hir.Hir.module_ option * Va_base.Span.t list
(** Neutralize and re-analyze in rounds until the text typechecks, returning the
    recovered HIR and every neutralized region, so callers can suppress types
    that depended on a region. [None] when recovery does not converge within the
    round cap. *)

val cached :
  table:
    (string, Va_hir.Hir.module_ option * Va_base.Span.t list) Driver_lsp_cache.t ->
  Va_base.Target.t ->
  documents:(string * string) list ->
  uri:string ->
  dep_paths:string list ->
  text:string ->
  analyze:(string -> Va_base.Diagnostic.t list * Va_hir.Hir.module_ option) ->
  Va_base.Diagnostic.t list ->
  Va_hir.Hir.module_ option * Va_base.Span.t list
(** [recover] memoized in [table] under a fingerprint of the root text, the open
    buffers, and every dependency's contents, so repeated hover and hint
    requests on a broken file do not re-run the rounds, and a dependency edit
    cannot serve stale types. Oversized files and files without errors recover
    nothing. *)
