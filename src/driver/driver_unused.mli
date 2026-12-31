val unused_warnings : Va_base.Target.t -> string -> Va_base.Diagnostic.t list

val unused_warnings_of_file :
  ?config:Driver_lint_config.t ->
  ?tracker:Driver_lint_allow.t ->
  Va_syntax.Ast.file ->
  Va_base.Diagnostic.t list
(** [unused_warnings] on an already-parsed file, at the [unused] family level in
    [config]. Pass the file's allow tracker when another producer shares it, so
    an [#[allow(unused)]] that suppresses a warning here is not later reported
    unused. *)
