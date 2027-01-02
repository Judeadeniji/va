(** Comment trivia for the AST formatter.

    The lexer discards plain comments and attaches doc comments only in some
    positions, so the formatter re-scans the source for every comment (skipping
    strings, raw/fenced strings, and char literals) and keeps them in a queue
    ordered by span. Printers consume comments as they walk the AST in source
    order: a comment is emitted just before the first node that starts after it,
    attached to the previous sibling when it trailed it on the same line, or
    before a closing delimiter. Every scanned comment is emitted exactly once.
*)

open Va_base

exception Unrepresentable

(** Raised only for invalid AST shapes a successful parse cannot produce;
    [Format.format_source] turns it into a diagnostic. *)

type comment_kind = Line | Block | Doc_line | Doc_block

type comment = {
  kind : comment_kind;
  text : string;
  start : int;
  end_ : int;
  line : int;
}

type state
type ty_ctx = Ty_top | Ty_member | Ty_prefix

type printers = {
  expr : state -> ctx:int -> Ast.expr -> Format_doc.t;
  block : state -> force:bool -> Ast.block -> Format_doc.t;
  item : state -> Ast.item -> Format_doc.t;
  ty : state -> ctx:ty_ctx -> Ast.ty -> Format_doc.t;
}
(** The mutually recursive printers, tied together in [Format]. *)

val make : string -> state

val no_block : state -> bool
(** The parser disables block-argument call sugar throughout header contexts
    (conditions, scrutinees, iterables, guards, pattern range operands),
    including nested blocks. [with_no_block] mirrors that while building a
    header subtree. *)

val with_no_block : state -> (unit -> Format_doc.t) -> Format_doc.t
val shebang : state -> string option
val char_at : state -> int -> char option
val starts_with_at : state -> int -> string -> bool
val is_doc : comment -> bool
val peek_comment : state -> comment option
val has_comment_before : state -> int -> bool

val blank_between : state -> int -> int -> bool
(** [blank_between st a b]: the source between offsets [a] and [b] contains a
    blank line. Printers preserve it where the blank line carries meaning, such
    as the separation that makes a top-of-file doc block a module doc. *)

val take_before : state -> int -> comment list
(** Consume and return the comments starting before [offset]. *)

val inline_before : state -> int -> Format_doc.t
(** Consume comments before [offset] as an inline fragment: block comments
    followed by a space, line comments followed by a hardline. *)

val leading_before : state -> int -> Format_doc.t
(** Consume comments before [offset] as own-line fragments, each ending in a
    hardline. *)

type elem = { start : int; end_ : int; build : unit -> Format_doc.t }
(** One element of a sequence or comma list. [build] is called after the
    element's leading comments have been taken, so it may itself consume
    comments inside the element. *)

val seq : state -> close_off:int -> elem list -> Format_doc.t
(** Newline-separated elements (items, statements, fields, variants, arms):
    trailing comments attach to the previous element, leading comments get their
    own lines, one blank line is preserved, and comments before [close_off] are
    emitted after the last element. *)

val comma_list :
  state ->
  open_:string ->
  close:string ->
  pad:bool ->
  ?first_inline:bool ->
  after_off:int ->
  close_char:char ->
  elem list ->
  Format_doc.t
(** A bracketed comma list that stays on one line when it fits in the width and
    otherwise breaks one element per line with a trailing comma. [pad] puts
    spaces inside the brackets when flat. [first_inline] keeps the first element
    on the opening line even when broken (record literals: the parser only
    recognises them when a field follows the [{] on the same line). Closing
    comments are those before the next [close_char] in the source after the last
    element (or after [after_off] when the list is empty), which works where the
    AST span does not cover the closing bracket. *)
