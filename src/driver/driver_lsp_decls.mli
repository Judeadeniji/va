(** Declaration extraction for the language server: top-level declarations,
    struct fields, enum variants, locals, and import bindings, all from the
    recovered AST so broken files still yield what they can. *)

include module type of Driver_lsp_decl

val path_of_uri : string -> string
val uri_of_path : string -> string

val declarations : ?uri:string -> Va_base.Target.t -> string -> decl list
(** Top-level declarations of one document, including test and bench blocks and
    import bindings as [KModule]. A doc block at the top of the file separated
    from the first declaration by a blank line is the module doc, not that
    declaration's doc; see [module_doc]. *)

val locals : ?uri:string -> Va_base.Target.t -> string -> decl list
(** Parameters and local bindings anywhere in the document. [dfull] is the
    enclosing top-level item, which bounds rename and references. *)

val import_bindings :
  Va_base.Target.t -> string -> (string * string * Va_base.Span.t) list
(** (alias, import literal, alias span) for each import binding. *)

val chain_of_expr : Va_syntax.Ast.expr -> string list option
(** Dotted chain of a name or field expression, for example [["helper"; "add"]]
    or [["p"; "sum"]]. [None] for other shapes. *)

val pattern_names : Va_syntax.Ast.pattern -> Va_syntax.Ast.ident list
(** Names a pattern binds, destructuring included. *)

val import_literal_of : Va_syntax.Ast.binding -> string option
(** The literal of an [@import("...")] binding, when it is one. *)

val forget_uri : string -> unit
(** Drop a closed document's cached declarations and locals. *)
