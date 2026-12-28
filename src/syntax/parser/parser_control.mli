(** Control-flow expressions: [if]/[else] (D-CTL-1), [switch] arms (D-CTL-2),
    and [while] with optional label and capture (D-CTL-3). *)

val parse_if : Parser_state.parsers -> Parser_state.t -> bool -> Ast.expr
(** Parse [if ...] (the [if] keyword is current). The flag marks [comptime if].
*)

val parse_while :
  Parser_state.parsers -> Parser_state.t -> Ast.ident option -> Ast.expr
(** Parse [while ...] (the [while] keyword is current) with an optional [:label]
    already consumed. *)

val parse_switch : Parser_state.parsers -> Parser_state.t -> Ast.expr
(** Parse [switch ...] (the [switch] keyword is current). *)

val parse_header_expr : Parser_state.parsers -> Parser_state.t -> Ast.expr
(** Parse a header expression ([for] iterable, guard) where a following [{]
    opens the body rather than a block argument. *)
