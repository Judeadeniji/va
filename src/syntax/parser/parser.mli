open Va_base
(** Parser. Skeleton placeholder; returns placeholder AST nodes. *)

val parse_expr : Target.t -> string -> (Ast.expr, Diagnostic.t list) result
val parse_stmt : Target.t -> string -> (Ast.stmt, Diagnostic.t list) result
val parse_file : Target.t -> string -> (Ast.file, Diagnostic.t list) result
