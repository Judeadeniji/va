(** Pattern parsing: bindings (D-VAL-8), parameters, [for], and [switch] arms
    (D-CTL-2). Whether a pattern is irrefutable in a given position is checked
    after parsing. *)

val parse_pattern : Parser_state.parsers -> Parser_state.t -> Ast.pattern
