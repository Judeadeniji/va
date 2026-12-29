(** Field and argument names at a cursor, from the recovered AST: record literal
    fields, named arguments, enum payload fields, record pattern fields, and the
    field name in [@offset_of]. These names stand alone with no receiver chain,
    so the dotted-chain resolver cannot see them. *)

type context =
  | Record_field of string list * string
      (** Type path and field name: [Point { x: 1 }]. *)
  | Named_arg of string list * string
      (** Callee chain and argument name: [helper.add(a: 1)],
          [Shape.Rect(w: 2.0)], [p.sum(x: 1)]. *)
  | Pattern_field of string list * string
      (** Type path and field name: [case Point { x: px }]. *)
  | Shorthand of string list option
      (** Dot shorthand variant, with the expected type path when a binding
          annotation or return type supplies one. *)
  | Shorthand_field of string list option * string * string
      (** Payload field name of a shorthand variant constructor:
          [.Circle(radius: 1.0)]. Carries the expected type path, the variant
          name, and the field name. *)

val field_name_at : Va_base.Target.t -> string -> int -> context option
(** The field or argument name whose span contains the byte offset, with the
    type path or callee chain that owns it. Anonymous record literals resolve
    through a binding annotation or return type when one is in scope. [None]
    everywhere else. *)
