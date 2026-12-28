(** Block and statement parsing. Statements end at newlines (D-SYN-2); a
    statement ending in [}] may be followed by another on the same line. *)

val parse_block : Parser_state.parsers -> Parser_state.t -> Ast.block
val parse_stmt : Parser_state.parsers -> Parser_state.t -> Ast.stmt
