(** Per-source facts derived from one parse, cached by content digest across
    language-server requests so an unchanged dependency is read and hashed, not
    re-parsed. Resolution is never cached: callers still resolve every import
    literal on every request, so files created, deleted, or repointed are picked
    up; only the parse of byte-identical source is reused. *)

type t = {
  parsed : Va_syntax.Ast.file;
  parse_diags : Va_base.Diagnostic.t list;
  literals : string list;
      (** Import literals this target selects, deduplicated. *)
  bindings : (string * string * Va_base.Span.t) list;
      (** (alias, import literal, alias span) for top-level imports. *)
}

type table

val create_table : unit -> table
val of_source : table -> Va_base.Target.t -> string -> t
