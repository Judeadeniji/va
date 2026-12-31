val lint_warnings_of_file : Va_syntax.Ast.file -> Va_base.Diagnostic.t list
(** Control-flow and local-binding lint warnings for one parsed file: unused
    locals, dead stores, constant and redundant conditions, shadowing, identical
    branches, self-assignment, loops that cannot progress, switch arms covered
    by an earlier range, and [defer] inside a loop. Conservative by design: a
    check that cannot prove the problem from syntax and scope alone stays
    silent. *)

val lint_warnings : Va_base.Target.t -> string -> Va_base.Diagnostic.t list
(** [lint_warnings_of_file] on source text parsed with recovery. *)
