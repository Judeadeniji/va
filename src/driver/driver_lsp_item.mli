(** Completion item construction, shared by every completion context.

    Items stay lean: label, kind, one-line detail, and the insert text.
    Documentation is not in the initial list. Each item that has more to say
    carries a small [data] reference (the declaration's file, name, and name
    span, an intrinsic name, or a builtin note) and [completionItem/resolve]
    turns that reference into documentation when the user actually highlights
    the item. *)

val item :
  ?insert:string ->
  ?snippet:bool ->
  ?filter:string ->
  ?sort:string ->
  ?edits:Driver_lsp_json.json list ->
  ?text_edit:Driver_lsp_json.json ->
  ?data:Driver_lsp_json.json ->
  label:string ->
  kind:int ->
  detail:string ->
  unit ->
  Driver_lsp_json.json
(** One LSP CompletionItem. [edits] are additionalTextEdits (auto-import inserts
    its import binding there). *)

val decl_data : ?detail:string -> Driver_lsp_decls.decl -> Driver_lsp_json.json
(** The resolve reference for a declaration. [detail] is carried only when the
    item shows a detail the declaration alone cannot reproduce, such as a
    generic instantiation with substituted type arguments. *)

val decl_item :
  ?method_:bool ->
  ?label:string ->
  ?insert:string ->
  ?snippet:bool ->
  ?detail:string ->
  ?filter:string ->
  ?sort:string ->
  ?edits:Driver_lsp_json.json list ->
  ?text_edit:Driver_lsp_json.json ->
  Driver_lsp_decls.decl ->
  Driver_lsp_json.json
(** Item for a declaration. A payload variant inserts a constructor snippet with
    a tab stop per field, [Circle(radius: $1)], unless the caller overrides the
    insert text. *)

val builtin_item :
  label:string ->
  kind:int ->
  detail:string ->
  doc:string ->
  Driver_lsp_json.json
(** Item for a compiler-provided member with no source declaration, such as
    [len] on a string or slice. The doc rides in [data] because there is no
    declaration for resolve to re-read. *)

val builtin_fn_item : Driver_lsp_builtins.t -> Driver_lsp_json.json
(** Item for a compiler-known name such as [assert], inserting the call snippet.
    Signature and doc ride in [data] for resolve. *)

val intrinsic_item : Driver_lsp_intrinsics.t -> Driver_lsp_json.json
(** Item for an [@intrinsic], inserting the name and argument snippet. The [@]
    the user typed stays. *)
