(** Canonical formatter entrypoint for [va fmt] and LSP formatting: prints from
    the parsed AST, preserving comments. Invalid syntax is returned untouched.
*)

val format_source : string -> string
