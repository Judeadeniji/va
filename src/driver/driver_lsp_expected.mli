(** Expected enum types for dot shorthand and switch case completion.

    A shorthand variant ([.Green]) names no enum, so the context has to: a
    binding annotation, a return type, an assignment target, a call argument's
    parameter type, a record field type, a list element type, or the other side
    of a comparison. An error union contributes its error enum, so [.TooBig]
    completes in an [i32 | ParseError] position. When the context names no enum,
    the result is empty and callers offer and resolve nothing rather than
    guessing a visible enum. *)

val expected_enums_at :
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  int ->
  Driver_lsp_decls.decl list

val expected_types_at :
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  int ->
  Driver_lsp_decls.decl list

val scrutinee_enums :
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  Va_syntax.Ast.expr ->
  Driver_lsp_decls.decl list

val visible_enums :
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  Driver_lsp_decls.decl list
