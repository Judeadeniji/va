open Va_base
(** Facade for the [va.syntax] library. Pure; no I/O. *)

module Token = Token
module Lexer = Lexer
module Ast = Ast
module Parser = Parser
module Ast_pp = Ast_pp
module Format = Format

val parse_expr : Target.t -> string -> (Ast.expr, Diagnostic.t list) result
val parse_stmt : Target.t -> string -> (Ast.stmt, Diagnostic.t list) result
val parse_file : Target.t -> string -> (Ast.file, Diagnostic.t list) result
