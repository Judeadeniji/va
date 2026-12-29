(** Source-form rendering of types for editor display. *)

val render_ty : Va_syntax.Ast.ty -> string
(** Render a type as written, including array lengths and sentinel values from
    comptime expressions: [[3]i32], [[size]i32], [[*:0]u8]. *)

val render_const_expr : Va_syntax.Ast.expr -> string
(** A comptime expression as written: a discriminant value, an array length.
    Simple shapes only; anything else renders as [_]. *)

val render_param : Va_syntax.Ast.param -> string

val render_hir_ty : Va_hir.Hir.ty -> string option
(** Render a resolved type: [[3]i32], [collections.List(i32)], [?i32],
    [i32 | ParseError]. [None] for invalid and module types, which have no
    honest display form. *)

val demangle : string -> string
(** A canonical type-name segment in source form: [List$i32] renders
    [List(i32)], dropping any module-identity hash segment. *)

val display_segment : string -> string
(** One canonical path segment in display form: a file path segment renders as
    its module name. *)
