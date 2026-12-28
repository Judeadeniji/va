open Va_base

(** Recursive-descent + Pratt parser for VA v0.1 surface syntax.

    Pure: source text in, AST or diagnostics out, no I/O. Malformed input never
    raises and never stops at the first error: the parser records span-accurate
    diagnostics (E01xx, D-DIA-2), synchronises at line or block boundaries, and
    keeps parsing, so callers see every error in one pass. The [recover]
    entrypoints return the partial AST (with [Invalid] nodes where recovery
    happened) alongside the diagnostics. *)

val parse_expr : Target.t -> string -> (Ast.expr, Diagnostic.t list) result
val parse_stmt : Target.t -> string -> (Ast.stmt, Diagnostic.t list) result
val parse_file : Target.t -> string -> (Ast.file, Diagnostic.t list) result
val parse_type : Target.t -> string -> (Ast.ty, Diagnostic.t list) result

val parse_file_recover : Target.t -> string -> Ast.file * Diagnostic.t list
(** Parse with recovery: always returns a (possibly partial) file and all lexer
    \+ parser diagnostics, sorted by span start. *)

val parse_expr_recover : Target.t -> string -> Ast.expr * Diagnostic.t list
