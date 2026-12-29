(** Canonical formatter entrypoint for [va fmt] and LSP formatting: prints from
    the parsed AST, preserving comments. Invalid syntax is returned untouched;
    constructs the AST cannot represent fall back to a trivia-aware line
    formatter. *)

val format_source : string -> string
