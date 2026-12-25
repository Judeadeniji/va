open Va_base

(** Lexer scanner. Pure; target is passed explicitly. *)

val tokenize_recover : Target.t -> string -> Token.t list * Diagnostic.t list
(** Lex the source, recovering after malformed tokens. Always returns a token
    stream ending in [Token.Eof] plus every diagnostic found in source order. *)

val tokenize : Target.t -> string -> (Token.t list, Diagnostic.t list) result
(** Full lexing result. Returns [Error diagnostics] when any lexical error was
    found, collecting all errors rather than stopping at the first. *)
