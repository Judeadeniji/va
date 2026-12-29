(** Expressions, blocks, statements, and switch arms for the AST formatter.

    [ctx] is the minimum binding power the surrounding context requires; an
    expression that binds less tightly is parenthesised. Header contexts disable
    block-argument call sugar through [Format_trivia.with_no_block]. *)

open Va_base

val expr :
  Format_trivia.printers ->
  Format_trivia.state ->
  ctx:int ->
  Ast.expr ->
  Format_doc.t

val block :
  Format_trivia.printers ->
  Format_trivia.state ->
  force:bool ->
  Ast.block ->
  Format_doc.t
(** [force] prints a multi-line block even for a single statement (function and
    test bodies). *)

val stmt :
  Format_trivia.printers -> Format_trivia.state -> Ast.stmt -> Format_doc.t

val stmt_elem :
  Format_trivia.printers ->
  Format_trivia.state ->
  Ast.stmt ->
  Format_trivia.elem
