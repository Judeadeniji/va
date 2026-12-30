(** Completion, completion resolve, and signature help. *)

val completion :
  cache:Driver_lsp_diag.cache ->
  ?roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  ?trigger:string ->
  Va_base.Target.t ->
  string ->
  int ->
  bool * Driver_lsp_json.json list
(** Completion items at a byte offset, with the list's [isIncomplete] flag:
    import path lists are incomplete, so the client re-queries as the path is
    typed and drilled into folders instead of filtering the first list. A [/]
    trigger outside an import string completes nothing. Context decides the
    list: import paths inside [@import("...")], intrinsics after [@], attributes
    inside [#[...]], missing switch cases, members after a dot (inferred
    receivers included), shorthand variants after a leading dot, named argument
    and record field names, types in type position, and otherwise declarations,
    locals, builtin types, keyword snippets, and auto-imports. Items carry no
    documentation; see [resolve_item]. *)

val resolve_item :
  cache:Driver_lsp_diag.cache ->
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  Driver_lsp_json.json ->
  Driver_lsp_json.json
(** [completionItem/resolve]: add documentation (the hover form plus doc
    comment) and the enriched detail to an item from [completion], re-reading
    its declaration from the item's [data] reference. *)

val signature_help :
  cache:Driver_lsp_diag.cache ->
  ?roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  int ->
  Driver_lsp_json.json
(** LSP SignatureHelp for the call enclosing a byte offset, including intrinsic
    calls, or null when the callee is not a known function. *)
