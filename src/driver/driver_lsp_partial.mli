(** Suppression of types that depended on a neutralized region.

    Partial analysis (see [Driver_lsp_recover]) recovers a HIR from a file that
    does not typecheck by neutralizing the regions around its errors. A type
    read from that HIR is only honest when its proof did not touch a region: the
    binding whose initializer, iterable, condition, or scrutinee touched one, a
    return type inferred from a body containing one, and anything whose defining
    expression mentions a suppressed name, transitively. A written return type
    does not depend on its body and is never suppressed for a broken body. *)

val suppress_dependent :
  string ->
  Va_base.Span.t list ->
  (string * int) list ->
  Driver_lsp_binding_tys.binding_ty list ->
  (Va_base.Span.t * string * Va_base.Span.t option) list ->
  (string * Va_base.Span.t * string * Va_base.Span.t option) list ->
  (Va_base.Span.t * string) list ->
  (int * int * string) list ->
  Driver_lsp_binding_tys.binding_ty list
  * (Va_base.Span.t * string) list
  * (string * Va_base.Span.t * string) list
  * (int * string) list
  * (int * int * string) list
(** [suppress_dependent text regions annotated_fns bindings pattern_tys
     fn_returns closure_returns arg_hints] filters each list to the entries that
    did not depend on a region. [annotated_fns] holds (name, item start offset)
    for functions with a written return type. With no regions the lists pass
    through in display form. *)
