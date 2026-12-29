(** Source-form rendering of types for editor display. *)

val render_ty : Va_syntax.Ast.ty -> string
(** Render a type as written, including array lengths and sentinel values from
    comptime expressions: [[3]i32], [[size]i32], [[*:0]u8]. *)

val render_param : Va_syntax.Ast.param -> string

val render_hir_ty : Va_hir.Hir.ty -> string option
(** Render a resolved type: [[3]i32], [collections.List(i32)], [?i32],
    [i32 | ParseError]. [None] for invalid and module types, which have no
    honest display form. *)
