open Va_base

(** Lexer: UTF-8 source to spanned tokens. Pure; target is passed explicitly. *)

val tokenize : Target.t -> string -> (Token.t list, Diagnostic.t list) result
