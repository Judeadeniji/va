(** The syntax lint walker: control-flow and style families over one parsed file
    at the given levels, sharing the caller's allow tracker. *)

val syntax_warnings :
  Driver_lint_config.t ->
  Driver_lint_allow.t ->
  Va_syntax.Ast.file ->
  Va_base.Diagnostic.t list
