(** Cross-file resolution for the language server: imported module members,
    dotted chain resolution, and type definition lookup.

    Resolution is syntactic: annotations and initializer shapes that name a type
    (record literals, calls with a known return type, copies) supply the type of
    a value. The [roots] arguments are workspace root paths from initialize,
    used to locate the standard library source tree when the executable-relative
    search cannot. *)

open Driver_lsp_decls

val find_stdlib_package :
  roots:string list -> from_file:string -> string -> string option
(** Locate a standard library package source file: the compiler's own search
    first, then workspace roots and document/executable ancestors. Used by
    navigation and by diagnostics, so both agree on where a package lives. *)

val text_of_uri : documents:(string * string) list -> string -> string option
(** Open buffer text if present, else the file on disk. *)

val visible_from : uri:string -> decl -> bool
(** Whether a declaration may be named from a document: [pub] anywhere, unmarked
    fields only inside their own package, other unmarked declarations only in
    their defining module. *)

val module_text :
  ?roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  string ->
  (string * string) option
(** Resolve an import literal from a document to (uri, text), preferring open
    buffers. Standard library packages resolve to their source file when one can
    be located from the executable, the workspace roots, or the document's
    ancestors. *)

val members_of_literal :
  ?roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  decl list
(** Public members of the module an import literal names, including
    compiler-provided members that have no source declaration. *)

val module_members :
  ?roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  string ->
  decl list
(** Public members of the module bound to an import alias in a document. Empty
    when the alias is not an import or cannot be resolved. *)

val all_declarations :
  ?documents:(string * string) list ->
  ?roots:string list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  decl list
(** Own declarations plus public members of every imported module. *)

val members_of_type :
  ?roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  decl ->
  decl list
(** Fields and variants of a type plus methods whose [self] parameter names it.
    A type alias contributes the aliased type's members. *)

val resolve_type_path :
  ?roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  string list ->
  decl option
(** Resolve a type path such as [["Point"]], [["io"; "Writer"]], or a type
    function such as [["collections"; "List"]]. *)

val resolve_chain :
  ?roots:string list ->
  ?at:int ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  string list ->
  decl option
(** Resolve a dotted chain such as [["fmt"; "println"]], [["Color"; "Red"]], or
    [["point"; "x"]] where [point] has a known struct type. [at] is the byte
    offset of the use, which picks the local binding in scope there over a
    same-named binding in another item. *)

val type_decl_of :
  ?roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  decl ->
  decl option
(** The type declaration for a value: from its annotation, or inferred from its
    initializer when the initializer names a type. *)

val element_type_decl_of :
  ?roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  decl ->
  decl option
(** Like [type_decl_of], but for the element of a list or slice value: [xs[0].x]
    where [xs] was inferred from a list of records. *)

val call_result_type :
  ?roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  decl ->
  decl option
(** The type a call to this declaration produces: a function's return type, a
    variant's enum, or the type itself for a conversion. *)
