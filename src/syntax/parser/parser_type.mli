(** Type, field, parameter, and function-signature parsing. *)

val parse_type : Parser_state.parsers -> Parser_state.t -> Ast.ty
(** Parse a full type, including [|] unions (D-TYP-16). *)

val parse_fields : Parser_state.parsers -> Parser_state.t -> Ast.field list
(** Parse struct/record fields up to (not including) the closing [}]. Fields are
    separated by commas or newlines (D-TYP-4). *)

val parse_params : Parser_state.parsers -> Parser_state.t -> Ast.param list
(** Parse [(params)] including parentheses (D-FUN-5 rest parameters, D-MET-1
    [comptime] parameters, destructuring parameters). *)

val parse_fn_sig_tail :
  Parser_state.parsers -> Parser_state.t -> Ast.param list -> Ast.fn_sig
(** Given parsed parameters, parse the optional colon return type. *)

val reject_generics : Parser_state.t -> string -> unit
(** If a [<...>] type-parameter list follows, record the D-TYP-21 rejection
    diagnostic (E0110) and skip it. [what] names the declaration kind. *)

val parse_attributes :
  Parser_state.parsers -> Parser_state.t -> Ast.attribute list
(** Parse a run of [#[...]] attributes (possibly empty). *)

val literal_kind : Token.literal -> Ast.literal_kind
(** Map a lexer literal kind to the AST literal kind. *)
