open Va_base

(** Lexer scanner. Pure; target is passed explicitly. *)

val tokenize : Target.t -> string -> (Token.t list, Diagnostic.t list) result
