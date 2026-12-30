(** Type-based sink rules for the frame-bound [backdrop.Backdrop] view on
    expanded MIR types. *)

val contains : Mir.type_decl list -> Mir.ty -> bool
(** [contains decls ty] is true when [ty] contains a [backdrop.Backdrop] view at
    any depth, expanding nested structs, enum payloads, generic instantiations,
    aliases, and type-function results through [decls]. A function type does not
    contain a view. *)

val diag : Va_base.Span.t -> string -> Va_base.Diagnostic.t
(** E0511 for a view reaching the named sink, with the plain fix naming
    [backdrop.OwnedBackdrop]. *)

val is_variant_ctor : Mir.type_decl list -> string list -> bool
(** True when the path names an enum variant constructor, which lowers to a call
    rather than an aggregate instruction. *)
