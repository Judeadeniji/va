(** Lexical scope analysis for one document, for references and rename.

    The chain resolver in {!Driver_lsp_resolve} answers "what does this name
    mean here" for one cursor, but it picks the nearest preceding binding of a
    name inside an item, so a use after an inner block that shadowed the name
    would be attributed to the shadow. This walk tracks real block scope instead
    and records every bare name use with the binding it resolves to, including
    named placeholders inside [fmt] template strings, which are uses of the
    local they name. *)

type use = {
  uspan : int * int;
  ubinding : (int * int) option;
      (** Byte span of the binding name this use resolves to in the same file,
          or [None] when the name is bound by something with no renameable
          declaration span, such as a binding inside its own initializer. A name
          with no [use] entry at all is not a bare use: it is a member, field,
          variant, or named argument name, which the chain resolver owns. *)
}

val uses : Va_base.Target.t -> string -> use list
(** Every bare value or type name use in the document, with the binding it
    resolves to. Member names after a dot, record field names, and named
    argument names are not included. *)

val record_shorthands : Va_base.Target.t -> string -> (int * int) list
(** Byte spans of record shorthand names: [Point { x }] in a literal, where one
    token is both the field name and a use of the local [x], and
    [case Point { x }] in a pattern, where one token is both the field name and
    the binding. Renaming either side must expand the shorthand instead of
    renaming the token. *)

val pattern_shorthands :
  Va_base.Target.t -> string -> ((int * int) * string list * string) list
(** Pattern shorthand spans with the record type path and field name, so a field
    rename can find [case Point { x }] even though the token itself binds a
    local. *)
