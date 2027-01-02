(** The declaration record every editor surface shares: name, spans, one-line
    signature detail, hover note, doc comment, children, and the type facts
    resolution needs. Split from Driver_lsp_decls so enum and variant
    construction can build declarations without a module cycle; Driver_lsp_decls
    includes this module. *)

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
  dnote : string;
      (** One plain sentence under the signature in hover, for facts the
          signature alone does not carry. Empty when there is nothing to add. *)
  dhover : string;
      (** Hover form when it differs from [ddetail], for example a variant's
          [Green: Color = 5] against its qualified detail [Color.Green]. Empty
          means hover shows [ddetail]. *)
  ddoc : string;  (** Doc comment text with markers stripped, or empty. *)
  duri : string;
  dkind : kind;
  dpub : bool;
  dpkg : bool;  (** Unmarked field: visible only inside its own package. *)
  dparams : string list;  (** Rendered parameters for functions. *)
  dchildren : decl list;  (** Fields of a struct, variants of an enum. *)
  dty : string list option;
      (** Named type path from an annotation, for example [["Point"]] or
          [["io"; "Writer"]]. *)
  dimport : string option;  (** Import literal for module bindings. *)
  dself : string option;
      (** Receiver type name for an owner-qualified method, from its [self]
          parameter. A plain function naming a parameter [self] has none. *)
  dfirst : string option;  (** Type name of the first non-type parameter. *)
  dmethod : string option;
      (** Method name for an owner-qualified definition; [None] otherwise. *)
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
  dmust_consume : string list;
      (** Finisher names from #[must_consume(using = [...])] on a type. *)
  dfinisher_for : string option;
      (** Type this method finishes, when listed in its must-consume attribute.
      *)
  dinitializer : Va_base.Span.t option;
      (** Span of the initializer a binding's name is not yet in scope inside.
          [None] for closure initializers, which may recurse. *)
}

val render_ty : Va_syntax.Ast.ty -> string
val render_param : Va_syntax.Ast.param -> string
val is_builtin_type : string -> bool
val builtin_types : string list

val make :
  uri:string ->
  kind:kind ->
  name:string ->
  span:Va_base.Span.t ->
  full:Va_base.Span.t ->
  detail:string ->
  ?note:string ->
  ?hover:string ->
  ?doc:string ->
  ?pub:bool ->
  ?pkg:bool ->
  ?params:string list ->
  ?children:decl list ->
  ?ty:string list ->
  ?import:string ->
  ?self:string ->
  ?first:string ->
  ?method_:string ->
  ?parent:string ->
  ?init:init_hint ->
  ?param_spans:(string * Va_base.Span.t * string) list ->
  ?synthetic:bool ->
  ?annotated:bool ->
  ?must_consume:string list ->
  ?finisher_for:string ->
  ?init_span:Va_base.Span.t ->
  unit ->
  decl

val type_path : Va_syntax.Ast.ty -> string list option
(** Named type path of an annotation, looking through pointers, optionals,
    slices, and applied type functions. *)

val clean_doc : Va_syntax.Ast.doc list -> string
(** Doc comment text as markdown: markers stripped, paragraph breaks, list
    markers, and indentation kept. *)

val split_module_doc :
  string ->
  Va_syntax.Ast.item ->
  Va_syntax.Ast.doc list * Va_syntax.Ast.doc list
(** For the first item of a file, split its doc comments into (module docs,
    declaration docs). A doc block at the top of the file separated from what
    follows by a blank line documents the module. *)

val module_doc : Va_base.Target.t -> string -> string
(** The module doc of one document, empty when there is none. *)

val is_pub : Va_syntax.Ast.visibility -> bool
(** [pub]: usable by other modules. *)

val is_pkg : Va_syntax.Ast.visibility -> bool
(** Unmarked: module-only, or package-only for fields. *)
