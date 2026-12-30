(** The declaration at a cursor: import strings, declaration sites, record field
    names, named arguments, dot shorthand variants, members of receiver
    expressions, and ordinary dotted chains, in that order. *)

open Driver_lsp_decls

type resolved = { decl : decl; definition_only : bool }
(** [definition_only] marks occurrences that resolve for definition and hover
    but must not be renamed from, because occurrence search would miss the
    occurrence clicked: record field names, named arguments, pattern fields, and
    import strings. *)

val resolve_at_detailed :
  ?roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  int ->
  resolved option
(** Resolve the identifier at a byte offset. [roots] are workspace root paths
    from initialize, used to locate the standard library source tree when the
    executable-relative search cannot. *)

val resolve_at :
  ?roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  int ->
  decl option

val shorthand_variant :
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  expected:string list option ->
  string ->
  decl option
(** The variant a dot shorthand name refers to, from the expected type path
    alone, exactly as the compiler resolves it. [None] when no expected type
    is known: the shorthand is invalid there and is never guessed from
    visible enums. Signature help uses this for a shorthand payload
    constructor. *)
