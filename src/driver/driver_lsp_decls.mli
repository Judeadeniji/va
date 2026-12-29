(** Declaration extraction for the language server: top-level declarations,
    struct fields, enum variants, locals, and import bindings, all from the
    recovered AST so broken files still yield what they can. *)

type kind =
  | KFn
  | KStruct
  | KEnum
  | KType
  | KConst
  | KVar
  | KField
  | KVariant
  | KModule
  | KParam
  | KTest

type decl = {
  dname : string;
  dspan : Va_base.Span.t;  (** Span of the declared name. *)
  dfull : Va_base.Span.t;  (** Span of the whole declaration. *)
  ddetail : string;  (** Signature or declaration form, one line. *)
  ddoc : string;  (** Doc comment text with markers stripped, or empty. *)
  duri : string;
  dkind : kind;
  dpub : bool;
  dparams : string list;  (** Rendered parameters for functions. *)
  dchildren : decl list;  (** Fields of a struct, variants of an enum. *)
  dty : string list option;
      (** Named type path from an annotation, for example [["Point"]] or
          [["io"; "Writer"]]. *)
  dimport : string option;  (** Import literal for module bindings. *)
  dself : string option;
      (** Receiver type name for a method, from its [self] parameter. *)
}

val path_of_uri : string -> string
val uri_of_path : string -> string
val render_ty : Va_syntax.Ast.ty -> string
val is_builtin_type : string -> bool
val builtin_types : string list

val declarations : ?uri:string -> Va_base.Target.t -> string -> decl list
(** Top-level declarations of one document, including test and bench blocks and
    import bindings as [KModule]. *)

val locals : ?uri:string -> Va_base.Target.t -> string -> decl list
(** Parameters and local bindings anywhere in the document. [dfull] is the
    enclosing top-level item, which bounds rename and references. *)

val import_bindings :
  Va_base.Target.t -> string -> (string * string * Va_base.Span.t) list
(** (alias, import literal, alias span) for each import binding. *)

val make :
  uri:string ->
  kind:kind ->
  name:string ->
  span:Va_base.Span.t ->
  full:Va_base.Span.t ->
  detail:string ->
  ?doc:string ->
  ?pub:bool ->
  ?params:string list ->
  ?children:decl list ->
  ?ty:string list ->
  ?import:string ->
  ?self:string ->
  unit ->
  decl
