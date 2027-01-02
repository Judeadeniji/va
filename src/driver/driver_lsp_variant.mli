(** Enum, error-enum, variant, and field declarations for the language server. A
    variant's detail is its qualified signature, [Color.Green] or
    [Shape.Circle(radius: f64)], for symbols and completion; its hover form is
    terse binding style plus the assigned value, [Green: Color = 5]. *)

val field_decl :
  uri:string ->
  parent_pub:bool ->
  ?parent:string ->
  Va_syntax.Ast.field ->
  Driver_lsp_decl.decl
(** A struct field or a variant payload field. Hover is the field's [name: type]
    and its doc comment, nothing else. *)

val enum_decl :
  uri:string ->
  doc:string ->
  full:Va_base.Span.t ->
  name:Va_syntax.Ast.ident ->
  vis:Va_syntax.Ast.visibility ->
  backing:Va_syntax.Ast.ty option ->
  error:bool ->
  variants:Va_syntax.Ast.variant list ->
  ?must_consume:string list ->
  unit ->
  Driver_lsp_decl.decl
(** An [enum] or [enum(error)] declaration with its variants as children, each
    carrying its payload fields as children of its own. [backing] is the written
    backing type, as in [enum Color : u8]. *)
