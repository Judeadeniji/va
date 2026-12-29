val unused_warnings : Va_base.Target.t -> string -> Va_base.Diagnostic.t list

val unused_warnings_of_file : Va_syntax.Ast.file -> Va_base.Diagnostic.t list
(** [unused_warnings] on an already-parsed file. *)
