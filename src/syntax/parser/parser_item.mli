(** Declaration/item parsing: functions, structs, enums, type aliases, bindings,
    [extern], [test]/[bench] blocks, attributes, doc comments, and visibility
    (docs/01, 02, 05, 08, 14). *)

val parse_item : Parser_state.parsers -> Parser_state.t -> Ast.item

val parse_file_items : Parser_state.parsers -> Parser_state.t -> Ast.item list
(** Parse items until [Eof], recovering after malformed items so later
    declarations are still parsed. *)
