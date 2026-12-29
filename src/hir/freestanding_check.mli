val check : Va_syntax.Ast.file -> Va_base.Diagnostic.t list
(** Errors for hosted imports and hosted members used in a freestanding build.
    Runs on the pruned file. *)
