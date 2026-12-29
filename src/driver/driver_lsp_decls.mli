(** Declaration extraction for the language server: top-level declarations,
    struct fields, enum variants, locals, and import bindings, all from the
    recovered AST so broken files still yield what they can. *)

type init_hint =
  | Init_record of string list
  | Init_call of string list
  | Init_name of string list
  | Init_list of init_hint
      (** How an unannotated binding got its value, when the initializer shape
          names a type. [Init_list] wraps the first element's hint and describes
          the element type, not the list itself. *)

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
  dparent : string option;  (** Enclosing type name for fields and variants. *)
  dinit : init_hint option;  (** Initializer hint for unannotated bindings. *)
  dparam_spans : (string * Va_base.Span.t * string) list;
      (** (name, name span, rendered parameter) for functions, so a named
          argument can jump to the parameter it names. *)
  dsynthetic : bool;
      (** Compiler-provided, with no source declaration to rename. *)
  dannotated : bool;
      (** The declaration wrote its type in source. Inlay hints only fill in
          types the user did not write. *)
  dinitializer : Va_base.Span.t option;
      (** Span of the initializer a binding's name is not yet in scope inside.
          [None] for closure initializers, which may recurse. *)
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
  ?parent:string ->
  ?init:init_hint ->
  ?param_spans:(string * Va_base.Span.t * string) list ->
  ?synthetic:bool ->
  ?annotated:bool ->
  ?init_span:Va_base.Span.t ->
  unit ->
  decl

val type_path : Va_syntax.Ast.ty -> string list option
(** Named type path of an annotation, looking through pointers, optionals,
    slices, and applied type functions. *)

val chain_of_expr : Va_syntax.Ast.expr -> string list option
(** Dotted chain of a name or field expression, for example [["helper"; "add"]]
    or [["p"; "sum"]]. [None] for other shapes. *)

val pattern_names : Va_syntax.Ast.pattern -> Va_syntax.Ast.ident list
(** Names a pattern binds, destructuring included. *)

val import_literal_of : Va_syntax.Ast.binding -> string option
(** The literal of an [@import("...")] binding, when it is one. *)
