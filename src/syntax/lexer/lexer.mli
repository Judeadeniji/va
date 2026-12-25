open Va_base

(** Lexer: UTF-8 source to spanned tokens. Pure; target is passed explicitly. *)

type output = { tokens : Token.t list; diagnostics : Diagnostic.t list }
(** Recovered lexer output. [tokens] always ends with [Token.Eof]. *)

val tokenize : Target.t -> string -> (Token.t list, Diagnostic.t list) result
(** Lex source. On any lexical error, returns all diagnostics rather than just
    the first. *)

val tokenize_recover : Target.t -> string -> output
(** Lex source and return both the recovered token stream and all diagnostics.
    Malformed tokens are skipped so later source is still lexed. *)
