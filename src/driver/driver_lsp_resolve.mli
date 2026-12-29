(** Cross-file resolution for the language server: imported module members,
    dotted chain resolution, type definition lookup, and diagnostics. *)

open Driver_lsp_decls

val diagnostics_of :
  ?documents:(string * string) list ->
  ?uri:string ->
  Va_base.Target.t ->
  string ->
  Va_base.Diagnostic.t list

val text_of_uri : documents:(string * string) list -> string -> string option
(** Open buffer text if present, else the file on disk. *)

val module_text :
  documents:(string * string) list ->
  uri:string ->
  string ->
  (string * string) option
(** Resolve an import literal from a document to (uri, text), preferring open
    buffers. Standard library packages resolve to their source file when one
    exists. *)

val module_members :
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  string ->
  decl list
(** Public members of the module bound to an import alias in a document,
    including compiler-provided members that have no source declaration. Empty
    when the alias is not an import or cannot be resolved. *)

val all_declarations :
  ?documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  decl list
(** Own declarations plus public members of every imported module. *)

val members_of_type :
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  decl ->
  decl list
(** Fields and variants of a type plus methods whose [self] parameter names it.
*)

val resolve_type_path :
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  string list ->
  decl option

val resolve_chain :
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  string list ->
  decl option
(** Resolve a dotted chain such as [["fmt"; "println"]], [["Color"; "Red"]], or
    [["point"; "x"]] where [point] has a known struct type. *)

val resolve_at :
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  int ->
  decl option
(** Resolve the identifier chain at a byte offset. *)

val type_decl_of :
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  decl ->
  decl option
(** The struct, enum, or type alias declaration named by a declaration's type
    annotation, when it can be found. *)
