val lint_file :
  Driver_lint_config.t -> Va_syntax.Ast.file -> Va_base.Diagnostic.t list
(** Every syntax-level lint for one parsed file at the given levels: the
    enforced families (unused, dead store, constant condition, self-assignment,
    self-comparison, duplicate condition), the style families W0015 to W0026,
    naming when the package opted in, and unused or unknown [#[allow(...)]]. A
    check that cannot prove the problem from syntax and scope alone stays
    silent. *)

val lint_file_with :
  Driver_lint_config.t ->
  Va_syntax.Ast.file ->
  Va_base.Diagnostic.t list ->
  Va_base.Diagnostic.t list * Va_base.Diagnostic.t list
(** [lint_file] plus diagnostics from other passes (typechecker, MIR flow)
    filtered through the same [#[allow]] records, so an allow that silences an
    external diagnostic counts as used. Returns the lint diagnostics and the
    external diagnostics that remain. *)

val lint_warnings_of_file : Va_syntax.Ast.file -> Va_base.Diagnostic.t list
(** Lint findings for one parsed file. Enforced families are errors by default:
    unused locals, dead stores, constant and redundant conditions,
    self-assignment, redundant casts, self-comparison, and duplicate pure
    condition operands. The rest are warnings: shadowing, identical branches,
    switch arms covered by an earlier range, loops that cannot progress, [defer]
    inside a loop, identity operations, discarded pure results, float equality,
    empty blocks, needless bare [return], redundant [else], collapsible [if], a
    [var] that is never changed, redundant annotations, redundant [pub],
    unnecessary [unsafe], and inline imports. Conservative by design: a check
    that cannot prove the problem from syntax, scope, and simple annotations
    alone stays silent. *)

val lint_warnings : Va_base.Target.t -> string -> Va_base.Diagnostic.t list
(** [lint_warnings_of_file] on source text parsed with recovery. *)

val lint_source :
  Driver_lint_config.t ->
  Va_base.Target.t ->
  string ->
  Va_base.Diagnostic.t list
(** [lint_file] on source text parsed with recovery. *)

val lint_source_with :
  Driver_lint_config.t ->
  Va_base.Target.t ->
  string ->
  Va_base.Diagnostic.t list ->
  Va_base.Diagnostic.t list * Va_base.Diagnostic.t list
(** [lint_file_with] on source text parsed with recovery. *)
