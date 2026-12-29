(** Types, patterns, parameters, fields, and attributes for the AST formatter.
    Expression printing is taken from [Format_trivia.printers] to break the
    module cycle. *)

open Va_base

val visibility : Ast.visibility -> Format_doc.t
val path : Ast.ident list -> Format_doc.t
val literal : Ast.literal -> Format_doc.t

val docs_attrs :
  Format_trivia.printers ->
  Format_trivia.state ->
  upto:int ->
  Ast.attribute list ->
  Format_doc.t
(** Doc comments and attributes interleaved in source order, each on its own
    line, up to the declaration starting at [upto]. Plain comments in between
    are preserved the same way. *)

val attribute :
  Format_trivia.printers -> Format_trivia.state -> Ast.attribute -> Format_doc.t

val field :
  Format_trivia.printers -> Format_trivia.state -> Ast.field -> Format_doc.t

val field_start : Ast.field -> int

val field_elem :
  Format_trivia.printers ->
  Format_trivia.state ->
  Ast.field ->
  Format_trivia.elem

val param :
  Format_trivia.printers -> Format_trivia.state -> Ast.param -> Format_doc.t

val param_elem :
  Format_trivia.printers ->
  Format_trivia.state ->
  Ast.param ->
  Format_trivia.elem

val fn_sig :
  Format_trivia.printers ->
  Format_trivia.state ->
  after_off:int ->
  Ast.fn_sig ->
  Format_doc.t
(** [(params)] plus the optional [: ret] tail, without the leading [fn] or
    allocator capture. [after_off] locates the parameter list in the source for
    closing-comment attachment. *)

val fn_type :
  Format_trivia.printers ->
  Format_trivia.state ->
  after_off:int ->
  Ast.fn_sig ->
  Format_doc.t
(** [fn[capture](params): ret] as a type or closure head. *)

val pattern :
  Format_trivia.printers -> Format_trivia.state -> Ast.pattern -> Format_doc.t

val ty :
  Format_trivia.printers ->
  Format_trivia.state ->
  ctx:Format_trivia.ty_ctx ->
  Ast.ty ->
  Format_doc.t
