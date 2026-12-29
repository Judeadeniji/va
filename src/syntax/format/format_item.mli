(** Top-level and nested declarations for the AST formatter. *)

open Va_base

val item :
  Format_trivia.printers -> Format_trivia.state -> Ast.item -> Format_doc.t

val item_elem :
  Format_trivia.printers ->
  Format_trivia.state ->
  Ast.item ->
  Format_trivia.elem

val item_start : Ast.item -> int
val item_end : Ast.item -> int
