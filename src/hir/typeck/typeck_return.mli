(** Explicit-return analysis shared by function and closure checking.

    A function body never returns its last expression implicitly: the return
    type is the annotation when present, otherwise it is inferred from explicit
    [return] statements only. A body with no returns is [void]. Value-yielding
    control flow (if/switch/block expressions) keeps its implicit value; only
    function bodies change. *)

val is_void_like : Hir.ty -> bool
(** [void], [void | E], or a union containing [void]: a bare [return] and
    falling off the end both produce the void success value. *)

val block_diverges : Hir.block -> bool
(** Every path through the block ends in [return]/[break]/[continue] or a
    never-typed expression (conservative). *)

val finish :
  Typeck_state.ctx ->
  name:string ->
  span:Va_base.Span.t ->
  annotated:Hir.ty option ->
  returns:(Hir.ty * Va_base.Span.t) list ->
  body:Hir.block ->
  Hir.ty
(** Resolve the return type and report a missing return on some path,
    inconsistent inferred returns, or a discarded error-union last expression.
    [name] is a display name like [`main`] or [this closure]. *)
