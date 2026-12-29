(** Wadler-style layout documents for the AST formatter (D-SYN-8).

    A [group] renders flat when it fits in the remaining width and breaks every
    [line]/[softline] inside it otherwise. [hardline] always breaks and forces
    enclosing groups to break. Text may contain newlines only for verbatim
    lexemes (fenced strings, block comments); such text never fits inside a flat
    group. *)

type t

val empty : t
val text : string -> t
val concat : t list -> t
val ( ^^ ) : t -> t -> t

val line : t
(** A space when flat, a newline when the enclosing group breaks. *)

val softline : t
(** Nothing when flat, a newline when the enclosing group breaks. *)

val hardline : t

val blankline : t
(** An empty line. *)

val indent : t -> t
val group : t -> t

val defer : (unit -> t) -> t
(** Defer building a document until it is forced during rendering. Printers
    consume comment trivia as they build, and OCaml argument evaluation order is
    unspecified, so side-effecting fragments are deferred and forced strictly
    left to right. *)

val force : t -> t
(** Force a deferred document now, running its side effects, and return an
    equivalent document. *)

val if_break : t -> t -> t
(** [if_break broken flat] picks by the enclosing group's mode. *)

val render : width:int -> t -> string
(** Render at the given column width with 4-space indentation steps. Indentation
    is emitted lazily, so blank lines carry no trailing whitespace and a [line]
    right after a [hardline] collapses into it. *)
