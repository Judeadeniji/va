(** Declaration, implementation, and document links for the language server,
    mapped onto what VA actually has.

    VA has no interfaces or inheritance, so these providers cover the honest
    subsets and return [null] elsewhere. Declaration follows an alias to the
    original: a type alias to the type it names, a binding that aliases a
    function or type to that declaration, and an import alias (including a
    re-export) to the imported file. Implementation goes from a type alias to
    the concrete type, from an enum to its variants and from a variant or error
    member to its enum, from a generic or type-function instantiation to its
    template, and from a vtable-shaped struct (one with function-typed fields,
    such as [io.Writer] or [mem.Allocator]) to the functions in the workspace
    and its own file that produce a value of it. Document links cover [@import]
    paths that resolve, dotted names in backticks in doc comments that resolve
    to a declaration, and URLs in comments. A broken import gets no link. *)

val declaration :
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  string ->
  string ->
  int ->
  Driver_lsp_json.json
(** [textDocument/declaration]: one Location, or [null] when the name at the
    offset has no declaration behind it (an intrinsic, a builtin type behind an
    alias, an unresolved name). *)

val implementation :
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  string ->
  string ->
  int ->
  Driver_lsp_json.json
(** [textDocument/implementation]: an array of Locations, or [null] when the
    symbol has no implementation meaning in VA, such as an ordinary function or
    struct. *)

val document_links :
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  string ->
  string ->
  Driver_lsp_json.json
(** [textDocument/documentLink]: links with inline targets and tooltips, so no
    resolve round trip is needed. *)
