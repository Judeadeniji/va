open Va_base
(** Lexer. Skeleton placeholder. Pure; target is passed explicitly. *)

val tokenize : Target.t -> string -> (Token.t list, Diagnostic.t list) result
