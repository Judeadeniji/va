(** Deterministic AST printer: canonical S-expressions, one node per form,
    stable across runs (AGENTS.md section 3.2). This is the golden-snapshot
    format for parser tests; it is not VA source and does not round-trip through
    the parser. Spans are omitted; use the AST directly for span assertions. *)

val expr_to_string : Ast.expr -> string
val stmt_to_string : Ast.stmt -> string
val type_to_string : Ast.ty -> string
val item_to_string : Ast.item -> string

val file_to_string : Ast.file -> string
(** Items joined by newlines; the empty file prints as [(file)]. *)
