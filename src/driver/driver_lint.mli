val lint_file :
  Driver_lint_config.t -> Va_syntax.Ast.file -> Va_base.Diagnostic.t list
(** Every syntax-level lint for one parsed file at the given levels: unused
    locals and declarations, dead stores, constant and redundant conditions,
    shadowing, identical branches, self-assignment, loops that cannot progress,
    switch arms covered by an earlier range, [defer] inside a loop, naming when
    the package opted in, and unused or unknown [#[allow(...)]]. A check that
    cannot prove the problem from syntax and scope alone stays silent. *)

val lint_warnings_of_file : Va_syntax.Ast.file -> Va_base.Diagnostic.t list
(** The control-flow families only, at default levels. *)

val lint_warnings : Va_base.Target.t -> string -> Va_base.Diagnostic.t list
(** [lint_warnings_of_file] on source text parsed with recovery. *)

val lint_source :
  Driver_lint_config.t ->
  Va_base.Target.t ->
  string ->
  Va_base.Diagnostic.t list
(** [lint_file] on source text parsed with recovery. *)
