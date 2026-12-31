open Va_base

(** Shared parser state and token-stream helpers.

    The parser is recursive descent with a Pratt expression core. Its mutually
    recursive parts (types, expressions, statements, items) live in sibling
    modules and call each other through the [parsers] record, which the [Parser]
    facade ties together once per parse. State is a local value threaded
    explicitly: no global mutable state (AGENTS.md section 3.1).

    Errors never raise: helpers record a [Diagnostic.t] in the state and return
    a recovery node, so one malformed construct yields multiple diagnostics and
    parsing continues at the next synchronisation point. Diagnostic codes are in
    the E01xx lexer/parser range (D-DIA-2); the lexer owns E0100-E0107 and the
    parser owns E0108 and up. *)

type t

type parsers = {
  p_expr : t -> int -> Ast.expr;
      (** Parse an expression whose operators bind at least as tightly as the
          given minimum binding power. *)
  p_block : t -> Ast.block;
  p_stmt : t -> Ast.stmt;
  p_type : t -> Ast.ty;
  p_pattern : t -> Ast.pattern;
  p_item : t -> Ast.item;
  p_params : t -> Ast.param list;
      (** Parse a parenthesised parameter list, parentheses included. *)
  p_fn_sig_tail : t -> Ast.param list -> Ast.fn_sig;
  p_if : t -> bool -> Ast.expr;
  p_while : t -> Ast.ident option -> Ast.expr;
  p_switch : t -> Ast.expr;
      (** Given parameters, parse an optional colon return type. *)
}

val make : Token.t list -> t
(** State over a token list that ends with [Token.Eof] (lexer invariant). *)

val diagnostics : t -> Diagnostic.t list
(** Diagnostics recorded so far, in source order. *)

val peek : t -> Token.t
val peek_at : t -> int -> Token.t
val peek_kind : t -> Token.kind

val peek2_kind : t -> Token.kind
(** Kind of the token after the current one, or [Eof]. *)

val peek_n_kind : t -> int -> Token.kind
val at_eof : t -> bool
val position : t -> int

val advance : t -> Token.t
(** Consume and return the current token. Never advances past [Eof]. *)

val error : t -> code:string -> Span.t -> string -> unit

val error_here : t -> code:string -> string -> unit
(** Record an error at the current token's span. *)

val describe : Token.t -> string
(** Human description of a token for diagnostics, e.g. [identifier `x`]. *)

val expect_punct : t -> Token.punct -> string -> bool
(** Consume the punctuation if present; otherwise record E0108 with the given
    expectation text and return [false] without consuming. *)

val eat_punct : t -> Token.punct -> bool
val eat_keyword : t -> Token.keyword -> bool
val at_punct : t -> Token.punct -> bool
val at_keyword : t -> Token.keyword -> bool

val skip_newlines : t -> unit
(** Consume [Newline] tokens. Used where D-SYN-2 line continuation applies:
    inside delimiters and after operators, commas, colons, and [=]. *)

val skip_newlines_before : t -> Token.punct -> bool
(** Consume [Newline] tokens only when the next non-newline token is the given
    punctuation, returning whether it is now current. For optional continuations
    ([=] after a binding type, [{] after an [extern] signature) where a newline
    otherwise terminates the declaration (D-SYN-2) and must not be consumed. *)

val skip_docs : t -> Ast.doc list
(** Consume documentation comments (and surrounding newlines), returning them in
    source order for attachment to the next declaration. *)

val span_join : Span.t -> Span.t -> Span.t
(** Smallest span covering both. Dummy spans are absorbed. *)

val ident_of : Token.t -> Ast.ident

val expect_ident : t -> string -> Ast.ident
(** Consume an identifier; on failure record E0108 and return a placeholder
    identifier at the current span without consuming. *)

val synchronise : t -> unit
(** Skip tokens until a newline, [}], or [Eof] is current. The synchronising
    token itself is not consumed. Guaranteed to make progress unless already at
    a synchronisation point. *)

val removed_keyword : string -> string option
(** If the identifier is a keyword removed by decision (D-SYN-5: [let], [union],
    [import], [loop], [as], [distinct], [undefined], plus
    [try]/[catch]/[match]/[val]/[orelse]), return a migration hint. *)

val no_block_call : t -> bool
(** Whether a following [{ ... }] must not be read as a block argument (set
    while parsing [if]/[while]/[for]/[switch] headers, whose body brace follows
    the condition). *)

val set_no_block_call : t -> bool -> unit

val no_type_application : t -> bool
(** Whether a following [(...)] must not be read as type application (set while
    parsing a conversion type such as [[]u8(buffer)], where the parentheses are
    the conversion call, D-TYP-12). *)

val set_no_type_application : t -> bool -> unit

val prev_kind : t -> Token.kind
(** Kind of the most recently consumed token, or [Eof]. *)
